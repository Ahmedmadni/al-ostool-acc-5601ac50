-- REVIEW ONLY. Immutable handoff envelope for a future Gate63 business
-- document. This is not a live business document, approval instance or posting.
begin;
create table if not exists public.onexa_inventory_adjustment_handoffs(
 id uuid primary key default gen_random_uuid(),
 proposal_id uuid not null unique references public.onexa_inventory_adjustment_proposals(id),
 tenant_id text not null,
 workflow_id uuid not null references public.onexa_approval_workflows(id),
 workflow_version integer not null check(workflow_version>0),
 workflow_snapshot jsonb not null check(jsonb_typeof(workflow_snapshot)='object'),
 source_envelope jsonb not null check(jsonb_typeof(source_envelope)='object'
 and source_envelope->>'document_type' is not distinct from 'inventory_adjustment'
 and source_envelope->'posting_authorized' is not distinct from 'false'::jsonb),
 prepared_by uuid not null,prepared_at timestamptz not null default clock_timestamp()
);
alter table public.onexa_inventory_adjustment_handoffs enable row level security;
drop policy if exists onexa_adjustment_handoff_read on public.onexa_inventory_adjustment_handoffs;
create policy onexa_adjustment_handoff_read on public.onexa_inventory_adjustment_handoffs for select to authenticated using(
 tenant_id=onexa_private.claim_tenant_id() and exists(select 1 from public.onexa_inventory_adjustment_proposals p
 where p.id=proposal_id and p.tenant_id=onexa_inventory_adjustment_handoffs.tenant_id));
revoke all on public.onexa_inventory_adjustment_handoffs from public,anon,authenticated;
grant select on public.onexa_inventory_adjustment_handoffs to authenticated;

create or replace function public.onexa_prepare_inventory_adjustment_handoff(_proposal_id uuid)
returns uuid language plpgsql security definer set search_path=pg_catalog,public as $handoff$
declare _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id();
 _p public.onexa_inventory_adjustment_proposals%rowtype;
 _w public.onexa_approval_workflows%rowtype;
 _existing public.onexa_inventory_adjustment_handoffs%rowtype;
 _e jsonb; _sim jsonb; _steps jsonb; _snapshot jsonb; _envelope jsonb;
 _actions text[]; _users uuid[]; _id uuid;
begin
 if _actor is null or nullif(_tenant,'') is null or onexa_private.is_active_member(_actor) is not true
 or onexa_private.has_module_action(_actor,'finance','create') is not true
 or onexa_private.has_module_action(_actor,'inventory','create') is not true
 or onexa_private.has_module_action(_actor,'finance','read') is not true
 or onexa_private.has_module_action(_actor,'inventory','read') is not true
 or onexa_private.has_module_action(_actor,'sales','read') is not true
 or onexa_private.has_module_action(_actor,'procurement','read') is not true then
 raise exception 'ONEXA_ADJUSTMENT_HANDOFF_FORBIDDEN'; end if;
 select * into _p from public.onexa_inventory_adjustment_proposals where id=_proposal_id and tenant_id=_tenant for update;
 if not found then raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_NOT_FOUND'; end if;
 if _p.cancelled_at is not null then raise exception 'ONEXA_ADJUSTMENT_ALREADY_CANCELLED'; end if;
 if _p.status is distinct from 'reviewed' or _p.reviewed_by is null or _p.reviewed_by=_p.submitted_by
 then raise exception 'ONEXA_ADJUSTMENT_REVIEW_REQUIRED'; end if;
 _e:=onexa_private.inventory_adjustment_proposal_evidence(_p.review_id,_p.period_code,_p.accounting_date,_p.offset_account_code,_p.reason);
 if _e is distinct from _p.evidence then raise exception 'ONEXA_ADJUSTMENT_PREVIEW_CHANGED'; end if;
 _sim:=public.onexa_inventory_adjustment_posting_precheck(_p.id);
 -- Conservative first contract: explicit distinct named users in exactly
 -- three required steps. Do not infer eligibility from fallback permissions.
 select * into _w from public.onexa_approval_workflows
 where tenant_id=_tenant and process_key='inventory_adjustment' and is_active for share;
 if not found or _w.allow_creator_approval is distinct from false or _w.allow_same_actor_all_steps is distinct from false
 then raise exception 'ONEXA_ADJUSTMENT_DEDICATED_WORKFLOW_REQUIRED'; end if;
 perform 1 from public.onexa_approval_workflow_steps where workflow_id=_w.id and tenant_id=_tenant order by step_order for share;
 select jsonb_agg(to_jsonb(s) order by s.step_order),array_agg(s.action_key order by s.step_order),
 array_agg(s.assignee_user_id order by s.step_order)
 into _steps,_actions,_users from public.onexa_approval_workflow_steps s where s.workflow_id=_w.id and s.tenant_id=_tenant;
 if _actions is distinct from array['review','approve','post']::text[]
 or cardinality(_users) is distinct from 3
 or (select count(distinct u) from unnest(_users) u)<>3
 or _actor=any(_users) or _p.submitted_by=any(_users) or _p.reviewed_by=_users[3]
 or exists(select 1 from public.onexa_approval_workflow_steps s where s.workflow_id=_w.id and s.tenant_id=_tenant
 and (s.is_required is distinct from true or s.assignee_kind is distinct from 'user' or s.minimum_approvals is distinct from 1
 or onexa_private.is_active_member(s.assignee_user_id) is not true
 or onexa_private.has_module_action(s.assignee_user_id,'inventory',case when s.action_key='post' then 'post' else 'approve' end) is not true
 or onexa_private.has_module_action(s.assignee_user_id,'finance',case when s.action_key='post' then 'post' else 'approve' end) is not true))
 then raise exception 'ONEXA_ADJUSTMENT_WORKFLOW_UNSAFE'; end if;
 _snapshot:=to_jsonb(_w)||jsonb_build_object('steps',_steps);
 _envelope:=jsonb_build_object('contract','inventory-adjustment-handoff-v1','document_type','inventory_adjustment',
 'module_key','inventory','proposal_id',_p.id,'review_id',_p.review_id,'tenant_id',_tenant,
 'legal_entity_id',_p.legal_entity_id,'branch_id',_p.branch_id,'warehouse_id',_p.warehouse_id,'item_id',_p.item_id,
 'currency',_p.currency,'revision',1,'accounting_date',_p.accounting_date,'period_code',_p.period_code,
 'gross_total',abs((_sim->>'value_delta')::numeric)::text,'quantity_delta',_sim->>'quantity_delta',
 'value_delta',_sim->>'value_delta','movement_unit_cost',_sim->>'movement_unit_cost',
 'balance_updated_at',_sim->'balance_updated_at','before_quantity',_sim->>'before_quantity','before_value',_sim->>'before_value',
 'after_quantity',_sim->>'after_quantity','after_value',_sim->>'after_value',
 'journal_lines',_sim->'journal_lines','proposal_evidence',_p.evidence,'reason',_p.reason,
 'posting_authorized',false,'business_document_created',false,'approval_instance_created',false);
 select * into _existing from public.onexa_inventory_adjustment_handoffs where proposal_id=_p.id and tenant_id=_tenant;
 if found then
 if _existing.prepared_by is distinct from _actor or _existing.workflow_snapshot is distinct from _snapshot
 or _existing.source_envelope is distinct from _envelope then raise exception 'ONEXA_ADJUSTMENT_HANDOFF_CHANGED'; end if;
 return _existing.id;
 end if;
 insert into public.onexa_inventory_adjustment_handoffs(proposal_id,tenant_id,workflow_id,workflow_version,workflow_snapshot,source_envelope,prepared_by)
 values(_p.id,_tenant,_w.id,_w.version,_snapshot,_envelope,_actor) returning id into _id;
 return _id;
end;
$handoff$;
revoke all on function public.onexa_prepare_inventory_adjustment_handoff(uuid) from public,anon,authenticated;
grant execute on function public.onexa_prepare_inventory_adjustment_handoff(uuid) to authenticated;
commit;
