-- REVIEW ONLY. Independent inventory count review, NOT Gate63 financial
-- approval or authority to adjust stock/GL. Install only after Staging UAT.
begin;
create table if not exists public.onexa_inventory_count_reviews(
 id uuid primary key default gen_random_uuid(),
 tenant_id text not null,
 legal_entity_id uuid not null references public.onexa_legal_entities(id),
 branch_id uuid not null references public.onexa_branches(id),
 warehouse_id uuid not null,
 item_id uuid not null,
 currency text not null check(currency ~ '^[A-Z]{3}$'),
 reference text not null check(length(btrim(reference)) between 1 and 200),
 evidence jsonb not null check(jsonb_typeof(evidence)='object' and evidence->>'source'='MANUAL_COUNT_PREVIEW'
  and evidence->'adjustment_authorized'='false'::jsonb),
 submitted_by uuid not null,
 submitted_at timestamptz not null default clock_timestamp(),
 status text not null default 'submitted' check(status in ('submitted','reviewed','rejected')),
 reviewed_by uuid, reviewed_at timestamptz, review_note text,
 unique(tenant_id,legal_entity_id,branch_id,warehouse_id,item_id,currency,reference),
 check((status='submitted' and reviewed_by is null and reviewed_at is null and review_note is null)
    or (status in ('reviewed','rejected') and reviewed_by is not null and reviewed_by<>submitted_by
     and reviewed_at is not null and length(btrim(review_note)) between 1 and 1000))
);
alter table public.onexa_inventory_count_reviews enable row level security;
drop policy if exists onexa_count_review_read on public.onexa_inventory_count_reviews;
create policy onexa_count_review_read on public.onexa_inventory_count_reviews for select to authenticated using(
 tenant_id=onexa_private.claim_tenant_id() and auth.uid() is not null
 and onexa_private.is_active_member(auth.uid()) is true
 and onexa_private.has_module_action(auth.uid(),'inventory','read') is true
 and onexa_private.has_module_action(auth.uid(),'finance','read') is true
 and onexa_private.has_module_action(auth.uid(),'sales','read') is true
 and onexa_private.has_module_action(auth.uid(),'procurement','read') is true
);
revoke all on public.onexa_inventory_count_reviews from public,anon,authenticated;
grant select on public.onexa_inventory_count_reviews to authenticated;

create or replace function public.onexa_submit_inventory_count_review(
 _legal_entity_id uuid,_branch_id uuid,_warehouse_id uuid,_item_id uuid,_currency text,
 _counted_quantity text,_counted_at timestamptz,_reference text,
 _observed_quantity text,_observed_value text,_observed_updated_at timestamptz
) returns uuid language plpgsql security definer set search_path=pg_catalog,public
as $submit$
declare _tenant text:=onexa_private.claim_tenant_id(); _actor uuid:=auth.uid(); _evidence jsonb; _id uuid;
begin
 if _actor is null or nullif(_tenant,'') is null
   or onexa_private.is_active_member(_actor) is not true
   or onexa_private.has_module_action(_actor,'inventory','create') is not true
   or onexa_private.has_module_action(_actor,'inventory','read') is not true
   or onexa_private.has_module_action(_actor,'finance','read') is not true
   or onexa_private.has_module_action(_actor,'sales','read') is not true
   or onexa_private.has_module_action(_actor,'procurement','read') is not true then
  raise exception 'ONEXA_COUNT_REVIEW_SUBMIT_FORBIDDEN';
 end if;
 -- No client-supplied variance or approval status. Lock the exact stock row
 -- so a concurrent stock update cannot slip between preview and submission.
 perform 1 from public.onexa_inventory_balances b
 where b.tenant_id=_tenant and b.legal_entity_id=_legal_entity_id and b.branch_id=_branch_id
 and b.warehouse_id=_warehouse_id and b.item_id=_item_id and b.valuation_currency=_currency
 for share;
 if not found then raise exception 'ONEXA_INVENTORY_COUNT_BALANCE_UNAVAILABLE'; end if;
 _evidence:=public.onexa_preview_inventory_count(_legal_entity_id,_branch_id,_warehouse_id,_item_id,_currency,
   _counted_quantity,_counted_at,_reference,_observed_quantity,_observed_value,_observed_updated_at);
 insert into public.onexa_inventory_count_reviews(tenant_id,legal_entity_id,branch_id,warehouse_id,item_id,currency,reference,evidence,submitted_by)
 values(_tenant,_legal_entity_id,_branch_id,_warehouse_id,_item_id,_currency,btrim(_reference),_evidence,_actor)
 on conflict(tenant_id,legal_entity_id,branch_id,warehouse_id,item_id,currency,reference) do nothing
 returning id into _id;
 if _id is null then raise exception 'ONEXA_COUNT_REVIEW_REFERENCE_ALREADY_USED'; end if;
 return _id;
end;
$submit$;
create or replace function public.onexa_decide_inventory_count_review(_id uuid,_decision text,_note text)
returns uuid language plpgsql security definer set search_path=pg_catalog,public
as $decide$
declare _tenant text:=onexa_private.claim_tenant_id(); _actor uuid:=auth.uid();
 _review public.onexa_inventory_count_reviews%rowtype; _fresh jsonb;
begin
 if _actor is null or nullif(_tenant,'') is null or onexa_private.is_active_member(_actor) is not true
 or onexa_private.has_module_action(_actor,'finance','approve') is not true
 or onexa_private.has_module_action(_actor,'finance','read') is not true
 or onexa_private.has_module_action(_actor,'inventory','read') is not true
 or onexa_private.has_module_action(_actor,'sales','read') is not true
 or onexa_private.has_module_action(_actor,'procurement','read') is not true then
  raise exception 'ONEXA_COUNT_REVIEW_DECISION_FORBIDDEN';
 end if;
 if _decision is null or _decision not in ('reviewed','rejected') or nullif(btrim(_note),'') is null
 or length(_note)>1000 then raise exception 'ONEXA_COUNT_REVIEW_DECISION_INVALID'; end if;
 select * into _review from public.onexa_inventory_count_reviews where id=_id and tenant_id=_tenant for update;
 if not found then raise exception 'ONEXA_COUNT_REVIEW_NOT_FOUND'; end if;
 if _review.submitted_by=_actor then raise exception 'ONEXA_COUNT_REVIEW_SELF_REVIEW_FORBIDDEN'; end if;
 if _review.status<>'submitted' then raise exception 'ONEXA_COUNT_REVIEW_ALREADY_DECIDED'; end if;
 if _decision='reviewed' then
   perform 1 from public.onexa_inventory_balances b where b.tenant_id=_tenant
   and b.legal_entity_id=_review.legal_entity_id and b.branch_id=_review.branch_id
   and b.warehouse_id=_review.warehouse_id and b.item_id=_review.item_id and b.valuation_currency=_review.currency
   for share;
   if not found then raise exception 'ONEXA_INVENTORY_COUNT_BALANCE_UNAVAILABLE'; end if;
   _fresh:=public.onexa_preview_inventory_count(_review.legal_entity_id,_review.branch_id,_review.warehouse_id,
    _review.item_id,_review.currency,_review.evidence->>'counted_quantity',
    (_review.evidence->>'counted_at')::timestamptz,_review.reference,
    _review.evidence->>'recorded_quantity',_review.evidence->>'recorded_value',
    (_review.evidence->>'balance_updated_at')::timestamptz);
   if _fresh is distinct from _review.evidence then raise exception 'ONEXA_COUNT_REVIEW_EVIDENCE_CHANGED'; end if;
 end if;
 update public.onexa_inventory_count_reviews set status=_decision,reviewed_by=_actor,
 reviewed_at=clock_timestamp(),review_note=btrim(_note)
 where id=_id and tenant_id=_tenant and status='submitted';
 if not found then raise exception 'ONEXA_COUNT_REVIEW_ALREADY_DECIDED'; end if;
 return _id;
end;
$decide$;
revoke all on function public.onexa_submit_inventory_count_review(uuid,uuid,uuid,uuid,text,text,timestamptz,text,text,text,timestamptz) from public,anon,authenticated;
grant execute on function public.onexa_submit_inventory_count_review(uuid,uuid,uuid,uuid,text,text,timestamptz,text,text,text,timestamptz) to authenticated;
revoke all on function public.onexa_decide_inventory_count_review(uuid,text,text) from public,anon,authenticated;
grant execute on function public.onexa_decide_inventory_count_review(uuid,text,text) to authenticated;
-- Capability hints for the UI only; mutation RPCs independently recheck.
create or replace function public.onexa_inventory_count_review_permissions()
returns jsonb language sql stable security invoker set search_path=pg_catalog,public
as $permissions$
 with allowed as (
 select auth.uid() is not null and nullif(onexa_private.claim_tenant_id(),'') is not null
 and onexa_private.is_active_member(auth.uid()) is true
 and onexa_private.has_module_action(auth.uid(),'inventory','read') is true
 and onexa_private.has_module_action(auth.uid(),'finance','read') is true
 and onexa_private.has_module_action(auth.uid(),'sales','read') is true
 and onexa_private.has_module_action(auth.uid(),'procurement','read') is true as can_read
 )
 select jsonb_build_object('read',can_read,
 'submit',can_read and onexa_private.has_module_action(auth.uid(),'inventory','create') is true,
 'decide',can_read and onexa_private.has_module_action(auth.uid(),'finance','approve') is true,
 'draft',can_read and onexa_private.has_module_action(auth.uid(),'finance','create') is true)
 from allowed;
$permissions$;
revoke all on function public.onexa_inventory_count_review_permissions() from public,anon,authenticated;
grant execute on function public.onexa_inventory_count_review_permissions() to authenticated;
commit;
