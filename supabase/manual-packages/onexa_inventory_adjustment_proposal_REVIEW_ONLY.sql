-- REVIEW ONLY. Unified shortage/excess proposal evidence, NOT Gate63
-- approval, posting authorization, physical certification or stock mutation.
begin;
create table if not exists public.onexa_inventory_adjustment_proposals(
 id uuid primary key default gen_random_uuid(),
 review_id uuid not null unique references public.onexa_inventory_count_reviews(id),
 tenant_id text not null,
 legal_entity_id uuid not null references public.onexa_legal_entities(id),
 branch_id uuid not null references public.onexa_branches(id),
 warehouse_id uuid not null,item_id uuid not null,
 currency text not null check(currency ~ '^[A-Z]{3}$'),
 kind text not null check(kind in ('shortage','excess')),
 period_code text not null check(period_code ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
 accounting_date date not null,offset_account_code text not null,
 reason text not null check(length(btrim(reason)) between 1 and 1000),
 evidence jsonb not null check(jsonb_typeof(evidence)='object'
 and evidence->'adjustment_authorized'='false'::jsonb
 and evidence->'posted'='false'::jsonb),
 submitted_by uuid not null,submitted_at timestamptz not null default clock_timestamp(),
 status text not null default 'submitted' check(status in ('submitted','reviewed','rejected')),
 reviewed_by uuid,reviewed_at timestamptz,review_note text,
 check((status='submitted' and reviewed_by is null and reviewed_at is null and review_note is null)
 or (status in ('reviewed','rejected') and reviewed_by is not null and reviewed_by<>submitted_by
 and reviewed_at is not null and review_note is not null and length(btrim(review_note)) between 1 and 1000))
);
-- Conservative hold: one active proposal per stock scope, even if two counts
-- have different references. A reviewed proposal remains held until a future
-- controlled cancellation or posting workflow is accepted.
create unique index if not exists onexa_inventory_adjustment_active_scope_uq
 on public.onexa_inventory_adjustment_proposals(tenant_id,legal_entity_id,branch_id,warehouse_id,item_id,currency)
 where status in ('submitted','reviewed');
alter table public.onexa_inventory_adjustment_proposals enable row level security;
drop policy if exists onexa_inventory_adjustment_proposal_read on public.onexa_inventory_adjustment_proposals;
create policy onexa_inventory_adjustment_proposal_read on public.onexa_inventory_adjustment_proposals
 for select to authenticated using(
 tenant_id=onexa_private.claim_tenant_id() and exists(
 select 1 from public.onexa_inventory_count_reviews r where r.id=review_id
 and r.tenant_id=onexa_inventory_adjustment_proposals.tenant_id));
revoke all on public.onexa_inventory_adjustment_proposals from public,anon,authenticated;
grant select on public.onexa_inventory_adjustment_proposals to authenticated;

-- Lock count, stock and open fiscal period before recreating the canonical
-- preview. Called only from privileged, explicitly authorized RPCs.
create or replace function onexa_private.inventory_adjustment_proposal_evidence(
 _review_id uuid,_period text,_date date,_offset text,_reason text
) returns jsonb language plpgsql security invoker set search_path=pg_catalog,public as $evidence$
declare _r public.onexa_inventory_count_reviews%rowtype; _result jsonb;
begin
 select * into _r from public.onexa_inventory_count_reviews
 where id=_review_id and tenant_id=onexa_private.claim_tenant_id() for share;
 if not found or _r.status is distinct from 'reviewed' then raise exception 'ONEXA_COUNT_REVIEW_REQUIRED'; end if;
 perform 1 from public.onexa_inventory_balances b
 where b.tenant_id=_r.tenant_id and b.legal_entity_id=_r.legal_entity_id and b.branch_id=_r.branch_id
 and b.warehouse_id=_r.warehouse_id and b.item_id=_r.item_id and b.valuation_currency=_r.currency for share;
 if not found then raise exception 'ONEXA_INVENTORY_COUNT_BALANCE_UNAVAILABLE'; end if;
 perform 1 from public.onexa_fiscal_periods p where p.tenant_id=_r.tenant_id
 and p.legal_entity_id=_r.legal_entity_id and p.period_code=_period and p.status='open'
 and _date between p.starts_on and p.ends_on for share;
 if not found then raise exception 'ONEXA_COUNT_ADJUSTMENT_PERIOD_INVALID'; end if;
 -- Preserve account mapping and chart identity until the decision commits.
 perform 1 from public.onexa_account_role_mappings m where m.tenant_id=_r.tenant_id
 and m.legal_entity_id=_r.legal_entity_id and m.account_role='inventory' for share;
 perform 1 from public.chart_of_accounts a where a.tenant_id=_r.tenant_id
 and (a.code=btrim(_offset) or exists(select 1 from public.onexa_account_role_mappings m
 where m.tenant_id=_r.tenant_id and m.legal_entity_id=_r.legal_entity_id
 and m.account_role='inventory' and m.account_code=a.code)) for share;
 if _r.evidence->>'difference_kind'='shortage' then
 _result:=public.onexa_preview_inventory_shortage_adjustment(_review_id,_period,_date,_offset,_reason);
 elsif _r.evidence->>'difference_kind'='excess' then
 perform 1 from public.onexa_inventory_excess_valuations where review_id=_review_id and tenant_id=_r.tenant_id for share;
 _result:=public.onexa_preview_inventory_excess_adjustment(_review_id,_period,_date,_offset,_reason);
 else raise exception 'ONEXA_COUNT_ADJUSTMENT_DIFFERENCE_REQUIRED'; end if;
 if _result->'posted' is distinct from 'false'::jsonb
 or _result->'adjustment_authorized' is distinct from 'false'::jsonb then
 raise exception 'ONEXA_COUNT_ADJUSTMENT_EVIDENCE_INVALID'; end if;
 return _result;
end;
$evidence$;
revoke all on function onexa_private.inventory_adjustment_proposal_evidence(uuid,text,date,text,text) from public,anon,authenticated;

create or replace function public.onexa_submit_inventory_adjustment_proposal(
 _review_id uuid,_period text,_date date,_offset text,_reason text,_confirmed_preview jsonb
) returns uuid language plpgsql security definer set search_path=pg_catalog,public as $submit$
declare _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id(); _r public.onexa_inventory_count_reviews%rowtype;
 _e jsonb; _id uuid;
begin
 if _actor is null or nullif(_tenant,'') is null or onexa_private.is_active_member(_actor) is not true
 or onexa_private.has_module_action(_actor,'finance','create') is not true
 or onexa_private.has_module_action(_actor,'finance','read') is not true
 or onexa_private.has_module_action(_actor,'inventory','read') is not true
 or onexa_private.has_module_action(_actor,'sales','read') is not true
 or onexa_private.has_module_action(_actor,'procurement','read') is not true then
 raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_FORBIDDEN'; end if;
 _e:=onexa_private.inventory_adjustment_proposal_evidence(_review_id,_period,_date,_offset,_reason);
 if _confirmed_preview is distinct from _e then raise exception 'ONEXA_ADJUSTMENT_PREVIEW_CHANGED'; end if;
 select * into strict _r from public.onexa_inventory_count_reviews where id=_review_id and tenant_id=_tenant;
 insert into public.onexa_inventory_adjustment_proposals(review_id,tenant_id,legal_entity_id,branch_id,warehouse_id,item_id,currency,kind,period_code,accounting_date,offset_account_code,reason,evidence,submitted_by)
 values(_r.id,_tenant,_r.legal_entity_id,_r.branch_id,_r.warehouse_id,_r.item_id,_r.currency,_r.evidence->>'difference_kind',_period,_date,btrim(_offset),btrim(_reason),_e,_actor)
 on conflict do nothing returning id into _id;
 if _id is null then raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_ALREADY_EXISTS_OR_SCOPE_HELD'; end if;
 return _id;
end;
$submit$;
create or replace function public.onexa_decide_inventory_adjustment_proposal(_id uuid,_decision text,_note text)
returns uuid language plpgsql security definer set search_path=pg_catalog,public as $decide$
declare _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id(); _p public.onexa_inventory_adjustment_proposals%rowtype; _e jsonb;
begin
 -- Current preview functions also require finance:create. Acceptance therefore
 -- requires both capabilities, pending a dedicated Gate63 integration.
 if _actor is null or nullif(_tenant,'') is null or onexa_private.is_active_member(_actor) is not true
 or onexa_private.has_module_action(_actor,'finance','approve') is not true
 or onexa_private.has_module_action(_actor,'finance','read') is not true
 or onexa_private.has_module_action(_actor,'inventory','read') is not true
 or onexa_private.has_module_action(_actor,'sales','read') is not true
 or onexa_private.has_module_action(_actor,'procurement','read') is not true then
 raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_FORBIDDEN'; end if;
 if _decision is null or _decision not in ('reviewed','rejected') or nullif(btrim(_note),'') is null or length(_note)>1000 then
 raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_DECISION_INVALID'; end if;
 select * into _p from public.onexa_inventory_adjustment_proposals where id=_id and tenant_id=_tenant for update;
 if not found then raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_NOT_FOUND'; end if;
 if _p.submitted_by=_actor then raise exception 'ONEXA_ADJUSTMENT_SELF_REVIEW_FORBIDDEN'; end if;
 if _p.status<>'submitted' then raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_ALREADY_DECIDED'; end if;
 if _decision='reviewed' then
 _e:=onexa_private.inventory_adjustment_proposal_evidence(_p.review_id,_p.period_code,_p.accounting_date,_p.offset_account_code,_p.reason);
 if _e is distinct from _p.evidence then raise exception 'ONEXA_ADJUSTMENT_PREVIEW_CHANGED'; end if;
 end if;
 update public.onexa_inventory_adjustment_proposals set status=_decision,reviewed_by=_actor,
 reviewed_at=clock_timestamp(),review_note=btrim(_note) where id=_id and tenant_id=_tenant and status='submitted';
 if not found then raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_ALREADY_DECIDED'; end if;
 return _id;
end;
$decide$;
revoke all on function public.onexa_submit_inventory_adjustment_proposal(uuid,text,date,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.onexa_submit_inventory_adjustment_proposal(uuid,text,date,text,text,jsonb) to authenticated;
revoke all on function public.onexa_decide_inventory_adjustment_proposal(uuid,text,text) from public,anon,authenticated;
grant execute on function public.onexa_decide_inventory_adjustment_proposal(uuid,text,text) to authenticated;
commit;
