-- REVIEW ONLY. Release an unposted reviewed proposal without rewriting
-- the original decision. Do not use after a posting workflow is introduced
-- until the release RPC and publisher share the same locked lifecycle.
begin;
alter table public.onexa_inventory_adjustment_proposals
 add column if not exists cancelled_by uuid,
 add column if not exists cancelled_at timestamptz,
 add column if not exists cancellation_reason text;
alter table public.onexa_inventory_adjustment_proposals
 drop constraint if exists onexa_adjustment_cancellation_complete;
alter table public.onexa_inventory_adjustment_proposals
 add constraint onexa_adjustment_cancellation_complete check(
 (cancelled_by is null and cancelled_at is null and cancellation_reason is null)
 or (status='reviewed' and cancelled_by is not null and cancelled_by<>submitted_by
 and cancelled_at is not null and reviewed_at is not null and cancelled_at>=reviewed_at
 and cancellation_reason is not null and length(btrim(cancellation_reason)) between 1 and 1000
 and evidence->'posted' is not distinct from 'false'::jsonb
 and evidence->'adjustment_authorized' is not distinct from 'false'::jsonb));
-- Atomic index replacement: no window permitting concurrent duplicate scope.
drop index if exists public.onexa_inventory_adjustment_active_scope_uq;
create unique index onexa_inventory_adjustment_active_scope_uq
 on public.onexa_inventory_adjustment_proposals(tenant_id,legal_entity_id,branch_id,warehouse_id,item_id,currency)
 where status in ('submitted','reviewed') and cancelled_at is null;

create or replace function public.onexa_cancel_reviewed_inventory_adjustment(_id uuid,_reason text)
returns uuid language plpgsql security definer set search_path=pg_catalog,public
as $release$
declare _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id(); _p public.onexa_inventory_adjustment_proposals%rowtype;
begin
 if _actor is null or nullif(_tenant,'') is null or onexa_private.is_active_member(_actor) is not true
 or onexa_private.has_module_action(_actor,'finance','approve') is not true
 or onexa_private.has_module_action(_actor,'finance','read') is not true
 or onexa_private.has_module_action(_actor,'inventory','read') is not true
 or onexa_private.has_module_action(_actor,'sales','read') is not true
 or onexa_private.has_module_action(_actor,'procurement','read') is not true then
 raise exception 'ONEXA_ADJUSTMENT_CANCELLATION_FORBIDDEN'; end if;
 if nullif(btrim(_reason),'') is null or length(_reason)>1000 then
 raise exception 'ONEXA_ADJUSTMENT_CANCELLATION_REASON_REQUIRED'; end if;
 select * into _p from public.onexa_inventory_adjustment_proposals where id=_id and tenant_id=_tenant for update;
 if not found then raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_NOT_FOUND'; end if;
 if _p.submitted_by=_actor then raise exception 'ONEXA_ADJUSTMENT_SELF_CANCELLATION_FORBIDDEN'; end if;
 if _p.cancelled_at is not null then raise exception 'ONEXA_ADJUSTMENT_ALREADY_CANCELLED'; end if;
 if _p.status is distinct from 'reviewed' or _p.reviewed_by is null or _p.reviewed_by=_p.submitted_by
 or _p.evidence->'posted' is distinct from 'false'::jsonb
 or _p.evidence->'adjustment_authorized' is distinct from 'false'::jsonb then
 raise exception 'ONEXA_ADJUSTMENT_NOT_CANCELLABLE'; end if;
 -- No stock or period recheck required to WITHDRAW an unposted proposal.
 -- Preserve original reviewed status, evidence and actors.
 update public.onexa_inventory_adjustment_proposals
 set cancelled_by=_actor,cancelled_at=clock_timestamp(),cancellation_reason=btrim(_reason)
 where id=_id and tenant_id=_tenant and status='reviewed' and cancelled_at is null;
 if not found then raise exception 'ONEXA_ADJUSTMENT_NOT_CANCELLABLE'; end if;
 return _id;
end;
$release$;
revoke all on function public.onexa_cancel_reviewed_inventory_adjustment(uuid,text) from public,anon,authenticated;
grant execute on function public.onexa_cancel_reviewed_inventory_adjustment(uuid,text) to authenticated;
commit;
