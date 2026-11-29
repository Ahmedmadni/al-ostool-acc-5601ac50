-- REVIEW ONLY: finance evidence for excess quantity, not stock or GL posting.
begin;
create table if not exists public.onexa_inventory_excess_valuations(
 review_id uuid primary key references public.onexa_inventory_count_reviews(id),
 tenant_id text not null,
 unit_cost numeric(20,6) not null check(unit_cost>0),
 quantity numeric(20,6) not null check(quantity>0),
 total_value numeric(20,4) not null check(total_value>0 and total_value=round(unit_cost*quantity,4)),
 valuation_reference text not null check(length(btrim(valuation_reference)) between 1 and 200),
 valuation_basis text not null check(length(btrim(valuation_basis)) between 1 and 1000),
 submitted_by uuid not null,
 submitted_at timestamptz not null default clock_timestamp(),
 status text not null default 'submitted' check(status in ('submitted','reviewed','rejected')),
 reviewed_by uuid, reviewed_at timestamptz, review_note text,
 check((status='submitted' and reviewed_by is null and reviewed_at is null and review_note is null)
 or (status in ('reviewed','rejected') and reviewed_by is not null and reviewed_by<>submitted_by
 and reviewed_at is not null and review_note is not null and length(btrim(review_note)) between 1 and 1000))
);
alter table public.onexa_inventory_excess_valuations enable row level security;
drop policy if exists onexa_excess_valuation_read on public.onexa_inventory_excess_valuations;
create policy onexa_excess_valuation_read on public.onexa_inventory_excess_valuations for select to authenticated using(
 tenant_id=onexa_private.claim_tenant_id() and exists(
 select 1 from public.onexa_inventory_count_reviews r where r.id=review_id and r.tenant_id=onexa_inventory_excess_valuations.tenant_id)
);
revoke all on public.onexa_inventory_excess_valuations from public,anon,authenticated;
grant select on public.onexa_inventory_excess_valuations to authenticated;

-- Revalidate the original count and hold the same stock row for the duration
-- of the calling transaction. This is not evidence of physical certification.
create or replace function onexa_private.recheck_excess_count(_review_id uuid)
returns public.onexa_inventory_count_reviews language plpgsql security invoker
set search_path=pg_catalog,public as $check$
declare _r public.onexa_inventory_count_reviews%rowtype; _fresh jsonb;
begin
 select * into _r from public.onexa_inventory_count_reviews
 where id=_review_id and tenant_id=onexa_private.claim_tenant_id() for share;
 if not found then raise exception 'ONEXA_COUNT_REVIEW_NOT_FOUND'; end if;
 if _r.status is distinct from 'reviewed' or _r.reviewed_by is null or _r.reviewed_by=_r.submitted_by
 or _r.evidence->>'difference_kind' is distinct from 'excess' then
 raise exception 'ONEXA_EXCESS_REVIEW_REQUIRED'; end if;
 perform 1 from public.onexa_inventory_balances b where b.tenant_id=_r.tenant_id
 and b.legal_entity_id=_r.legal_entity_id and b.branch_id=_r.branch_id
 and b.warehouse_id=_r.warehouse_id and b.item_id=_r.item_id and b.valuation_currency=_r.currency for share;
 if not found then raise exception 'ONEXA_INVENTORY_COUNT_BALANCE_UNAVAILABLE'; end if;
 _fresh:=public.onexa_preview_inventory_count(_r.legal_entity_id,_r.branch_id,_r.warehouse_id,_r.item_id,_r.currency,
 _r.evidence->>'counted_quantity',(_r.evidence->>'counted_at')::timestamptz,_r.reference,
 _r.evidence->>'recorded_quantity',_r.evidence->>'recorded_value',(_r.evidence->>'balance_updated_at')::timestamptz);
 if _fresh is distinct from _r.evidence then raise exception 'ONEXA_COUNT_REVIEW_EVIDENCE_CHANGED'; end if;
 return _r;
end;
$check$;
revoke all on function onexa_private.recheck_excess_count(uuid) from public,anon,authenticated;

create or replace function public.onexa_submit_excess_valuation(_review_id uuid,_unit_cost text,_reference text,_basis text)
returns uuid language plpgsql security definer set search_path=pg_catalog,public as $submit$
declare _actor uuid:=auth.uid(); _r public.onexa_inventory_count_reviews%rowtype; _cost numeric(20,6); _qty numeric(20,6); _total numeric(20,4);
begin
 if _actor is null or nullif(onexa_private.claim_tenant_id(),'') is null
 or onexa_private.is_active_member(_actor) is not true
 or onexa_private.has_module_action(_actor,'finance','create') is not true
 or onexa_private.has_module_action(_actor,'finance','read') is not true
 or onexa_private.has_module_action(_actor,'inventory','read') is not true
 or onexa_private.has_module_action(_actor,'sales','read') is not true
 or onexa_private.has_module_action(_actor,'procurement','read') is not true then
 raise exception 'ONEXA_EXCESS_VALUATION_FORBIDDEN'; end if;
 if _unit_cost is null or _unit_cost !~ '^[0-9]{1,14}([.][0-9]{1,6})?$'
 or nullif(btrim(_reference),'') is null or length(_reference)>200
 or nullif(btrim(_basis),'') is null or length(_basis)>1000 then
 raise exception 'ONEXA_EXCESS_VALUATION_INPUT_INVALID'; end if;
 _r:=onexa_private.recheck_excess_count(_review_id);
 _cost:=_unit_cost::numeric; _qty:=(_r.evidence->>'quantity_difference')::numeric;
 _total:=round(_cost*_qty,4);
 if _cost<=0 or _qty<=0 or _total<=0 then raise exception 'ONEXA_EXCESS_VALUATION_INPUT_INVALID'; end if;
 insert into public.onexa_inventory_excess_valuations(review_id,tenant_id,unit_cost,quantity,total_value,valuation_reference,valuation_basis,submitted_by)
 values(_r.id,_r.tenant_id,_cost,_qty,_total,btrim(_reference),btrim(_basis),_actor)
 on conflict(review_id) do nothing;
 if not found then raise exception 'ONEXA_EXCESS_VALUATION_ALREADY_EXISTS'; end if;
 return _r.id;
end;
$submit$;
create or replace function public.onexa_decide_excess_valuation(_review_id uuid,_decision text,_note text)
returns uuid language plpgsql security definer set search_path=pg_catalog,public as $decide$
declare _actor uuid:=auth.uid(); _v public.onexa_inventory_excess_valuations%rowtype; _r public.onexa_inventory_count_reviews%rowtype;
begin
 if _actor is null or nullif(onexa_private.claim_tenant_id(),'') is null
 or onexa_private.is_active_member(_actor) is not true
 or onexa_private.has_module_action(_actor,'finance','approve') is not true
 or onexa_private.has_module_action(_actor,'finance','read') is not true
 or onexa_private.has_module_action(_actor,'inventory','read') is not true
 or onexa_private.has_module_action(_actor,'sales','read') is not true
 or onexa_private.has_module_action(_actor,'procurement','read') is not true then
 raise exception 'ONEXA_EXCESS_VALUATION_FORBIDDEN'; end if;
 if _decision is null or _decision not in ('reviewed','rejected') or nullif(btrim(_note),'') is null or length(_note)>1000 then
 raise exception 'ONEXA_EXCESS_VALUATION_INPUT_INVALID'; end if;
 select * into _v from public.onexa_inventory_excess_valuations
 where review_id=_review_id and tenant_id=onexa_private.claim_tenant_id() for update;
 if not found then raise exception 'ONEXA_EXCESS_VALUATION_NOT_FOUND'; end if;
 if _v.submitted_by=_actor then raise exception 'ONEXA_EXCESS_SELF_REVIEW_FORBIDDEN'; end if;
 if _v.status<>'submitted' then raise exception 'ONEXA_EXCESS_VALUATION_ALREADY_DECIDED'; end if;
 if _decision='reviewed' then
 _r:=onexa_private.recheck_excess_count(_review_id);
 if _v.quantity is distinct from (_r.evidence->>'quantity_difference')::numeric
 or _v.total_value is distinct from round(_v.quantity*_v.unit_cost,4) then
 raise exception 'ONEXA_EXCESS_VALUATION_EVIDENCE_INVALID'; end if;
 end if;
 update public.onexa_inventory_excess_valuations set status=_decision,reviewed_by=_actor,reviewed_at=clock_timestamp(),review_note=btrim(_note)
 where review_id=_review_id and tenant_id=_v.tenant_id and status='submitted';
 if not found then raise exception 'ONEXA_EXCESS_VALUATION_ALREADY_DECIDED'; end if;
 return _review_id;
end;
$decide$;
revoke all on function public.onexa_submit_excess_valuation(uuid,text,text,text) from public,anon,authenticated;
grant execute on function public.onexa_submit_excess_valuation(uuid,text,text,text) to authenticated;
revoke all on function public.onexa_decide_excess_valuation(uuid,text,text) from public,anon,authenticated;
grant execute on function public.onexa_decide_excess_valuation(uuid,text,text) to authenticated;
commit;
