-- REVIEW ONLY. Materialize one protected Gate34 draft from a reviewed
-- handoff. Dedicated submission may create an actual Gate63 review task.
-- Dedicated review and approval are allowed; posting remains blocked.
begin;
create table if not exists public.onexa_inventory_adjustment_documents(
 handoff_id uuid primary key references public.onexa_inventory_adjustment_handoffs(id),
 proposal_id uuid not null unique references public.onexa_inventory_adjustment_proposals(id),
 tenant_id text not null,
 document_id uuid not null unique references public.onexa_business_documents(id) deferrable initially deferred,
 line_id uuid not null unique references public.onexa_business_document_lines(id) deferrable initially deferred,
 created_by uuid not null,created_at timestamptz not null default clock_timestamp()
);
alter table public.onexa_inventory_adjustment_documents enable row level security;
drop policy if exists onexa_adjustment_document_link_read on public.onexa_inventory_adjustment_documents;
create policy onexa_adjustment_document_link_read on public.onexa_inventory_adjustment_documents for select to authenticated using(
 tenant_id=onexa_private.claim_tenant_id() and exists(select 1 from public.onexa_inventory_adjustment_handoffs h
 where h.id=handoff_id and h.tenant_id=onexa_inventory_adjustment_documents.tenant_id));
revoke all on public.onexa_inventory_adjustment_documents from public,anon,authenticated;
grant select on public.onexa_inventory_adjustment_documents to authenticated;

-- Transaction-local capability: no user-settable GUC is accepted as proof.
-- Only the narrowly scoped server RPC/cancellation trigger inserts a permit.
create table if not exists onexa_private.adjustment_submission_permits(
 document_id uuid primary key,tenant_id text not null,actor_id uuid not null,
 transaction_id bigint not null,operation text not null check(operation in ('submit','cancel','decide'))
);
alter table onexa_private.adjustment_submission_permits drop constraint if exists adjustment_submission_permits_operation_check;
alter table onexa_private.adjustment_submission_permits add constraint adjustment_submission_permits_operation_check check(operation in ('submit','cancel','decide'));
revoke all on onexa_private.adjustment_submission_permits from public,anon,authenticated;
create or replace function onexa_private.has_adjustment_submission_permit(_doc uuid,_operation text)
returns boolean language sql volatile security definer set search_path=pg_catalog,public as $permit$
 select exists(select 1 from onexa_private.adjustment_submission_permits p
 where p.document_id=_doc and p.tenant_id=onexa_private.claim_tenant_id()
 and p.actor_id=auth.uid() and p.transaction_id=txid_current() and p.operation=_operation);
$permit$;
revoke all on function onexa_private.has_adjustment_submission_permit(uuid,text) from public,anon,authenticated;

-- The private link is reserved within the creation transaction; deferred FKs
-- require both rows by commit. A client cannot fabricate the link or reuse it.
create or replace function onexa_private.guard_adjustment_document_draft()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $guard$
declare _link public.onexa_inventory_adjustment_documents%rowtype; _h public.onexa_inventory_adjustment_handoffs%rowtype;
 _p public.onexa_inventory_adjustment_proposals%rowtype; _e jsonb;
begin
 if tg_op='DELETE' then
 if old.document_type='inventory_adjustment' then raise exception 'ONEXA_ADJUSTMENT_DRAFT_IMMUTABLE'; end if;
 return old;
 end if;
 if tg_op='UPDATE' then
 if old.document_type<>'inventory_adjustment' and new.document_type<>'inventory_adjustment' then return new; end if;
 select * into _link from public.onexa_inventory_adjustment_documents where document_id=old.id;
 select * into _p from public.onexa_inventory_adjustment_proposals where id=_link.proposal_id and tenant_id=_link.tenant_id;
 if old.document_type='inventory_adjustment' and old.status='draft' and new.status='submitted'
 and _p.status='reviewed' and _p.cancelled_at is null
 and onexa_private.has_adjustment_submission_permit(old.id,'submit')
 and new.submitted_by=auth.uid() and new.submitted_at is not null
 and (to_jsonb(new)-array['status','submitted_by','submitted_at','updated_at'])=
     (to_jsonb(old)-array['status','submitted_by','submitted_at','updated_at'])
 then return new; end if;
 if old.document_type='inventory_adjustment' and old.status='submitted' and new.status='approved'
 and _p.status='reviewed' and _p.cancelled_at is null
 and onexa_private.has_adjustment_submission_permit(old.id,'decide')
 and new.approved_by=auth.uid() and new.approved_at is not null
 and (to_jsonb(new)-array['status','approved_by','approved_at','updated_at'])=
     (to_jsonb(old)-array['status','approved_by','approved_at','updated_at'])
 then return new; end if;
 if old.document_type='inventory_adjustment' and old.status in ('draft','submitted','approved') and new.status='cancelled'
 and onexa_private.has_adjustment_submission_permit(old.id,'cancel')
 and _p.cancelled_at is not null and _p.cancelled_by=auth.uid()
 and new.cancelled_by=_p.cancelled_by and new.cancelled_at=_p.cancelled_at
 and (to_jsonb(new)-array['status','cancelled_by','cancelled_at','updated_at'])=
     (to_jsonb(old)-array['status','cancelled_by','cancelled_at','updated_at'])
 then return new; end if;
 raise exception 'ONEXA_ADJUSTMENT_DRAFT_IMMUTABLE';
 end if;
 if new.document_type<>'inventory_adjustment' then return new; end if;
 select * into _link from public.onexa_inventory_adjustment_documents where document_id=new.id and tenant_id=new.tenant_id;
 if not found then raise exception 'ONEXA_ADJUSTMENT_HANDOFF_LINK_REQUIRED'; end if;
 select * into strict _h from public.onexa_inventory_adjustment_handoffs where id=_link.handoff_id and tenant_id=_link.tenant_id;
 _e:=_h.source_envelope;
 if new.status is distinct from 'draft' or new.module_key is distinct from 'inventory'
 or new.origin is distinct from 'native' or new.revision is distinct from 1
 or new.created_by is distinct from _link.created_by or new.created_by is distinct from auth.uid()
 or new.legal_entity_id is distinct from (_e->>'legal_entity_id')::uuid
 or new.branch_id is distinct from (_e->>'branch_id')::uuid
 or new.currency is distinct from _e->>'currency'
 or new.accounting_date is distinct from (_e->>'accounting_date')::date
 or new.document_date is distinct from new.accounting_date
 or new.gross_total is distinct from (_e->>'gross_total')::numeric
 or new.subtotal is distinct from new.gross_total or new.tax_total is distinct from 0::numeric
 or new.discount_total is distinct from 0::numeric
 or new.source_snapshot is distinct from _e||jsonb_build_object('handoff_id',_h.id)
 or new.posted_journal_id is not null then raise exception 'ONEXA_ADJUSTMENT_DRAFT_EVIDENCE_INVALID'; end if;
 return new;
end;
$guard$;
drop trigger if exists onexa_adjustment_document_draft_guard on public.onexa_business_documents;
create trigger onexa_adjustment_document_draft_guard before insert or update or delete on public.onexa_business_documents
for each row execute function onexa_private.guard_adjustment_document_draft();

create or replace function onexa_private.guard_adjustment_document_line()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $guard$
declare _link public.onexa_inventory_adjustment_documents%rowtype; _e jsonb;
begin
 if tg_op in ('UPDATE','DELETE') then
 if exists(select 1 from public.onexa_inventory_adjustment_documents where document_id=old.document_id)
 then raise exception 'ONEXA_ADJUSTMENT_DRAFT_IMMUTABLE'; end if;
 if tg_op='DELETE' then return old; end if;
 end if;
 select * into _link from public.onexa_inventory_adjustment_documents where document_id=new.document_id;
 if not found then return new; end if;
 if tg_op<>'INSERT' then raise exception 'ONEXA_ADJUSTMENT_DRAFT_IMMUTABLE'; end if;
 select source_envelope into strict _e from public.onexa_inventory_adjustment_handoffs where id=_link.handoff_id;
 if new.id is distinct from _link.line_id or new.tenant_id is distinct from _link.tenant_id
 or new.item_id is distinct from (_e->>'item_id')::uuid or new.warehouse_id is distinct from (_e->>'warehouse_id')::uuid
 or new.line_number is distinct from 1 or new.quantity is distinct from abs((_e->>'quantity_delta')::numeric)
 or new.unit_price is distinct from (_e->>'movement_unit_cost')::numeric
 or new.net_amount is distinct from (_e->>'gross_total')::numeric or new.gross_amount is distinct from new.net_amount
 or new.tax_amount is distinct from 0::numeric or new.discount_amount is distinct from 0::numeric
 then raise exception 'ONEXA_ADJUSTMENT_DRAFT_LINE_INVALID'; end if;
 return new;
end;
$guard$;
drop trigger if exists onexa_adjustment_document_line_guard on public.onexa_business_document_lines;
create trigger onexa_adjustment_document_line_guard before insert or update or delete on public.onexa_business_document_lines
for each row execute function onexa_private.guard_adjustment_document_line();

-- Gate63's first review inserts a decision and can advance without changing
-- the header. Protect the runtime tables too; a header guard alone is unsafe.
create or replace function onexa_private.guard_adjustment_approval_instance()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $guard$
declare _linked boolean:=false;
begin
 if tg_op<>'INSERT' then
 select exists(select 1 from public.onexa_inventory_adjustment_documents where document_id=old.document_id) into _linked;
 if _linked then
 if tg_op='UPDATE' and old.status='active' and new.status in ('active','awaiting_post')
 and onexa_private.has_adjustment_submission_permit(old.document_id,'decide')
 and new.current_step_order>old.current_step_order
 and (to_jsonb(new)-array['status','current_step_id','current_step_order','updated_at'])=(to_jsonb(old)-array['status','current_step_id','current_step_order','updated_at'])
 then return new; end if;
 if tg_op='UPDATE' and old.status in ('active','awaiting_post') and new.status='cancelled'
 and onexa_private.has_adjustment_submission_permit(old.document_id,'cancel')
 and (to_jsonb(new)-array['status','completed_at','updated_at'])=(to_jsonb(old)-array['status','completed_at','updated_at'])
 then return new; end if;
 raise exception 'ONEXA_ADJUSTMENT_APPROVAL_MUTATION_FORBIDDEN';
 end if;
 if tg_op='DELETE' then return old; end if;
 end if;
 if exists(select 1 from public.onexa_inventory_adjustment_documents where document_id=new.document_id) then
 if tg_op='INSERT' and new.status='active' and new.started_by=auth.uid()
 and onexa_private.has_adjustment_submission_permit(new.document_id,'submit') then return new; end if;
 raise exception 'ONEXA_ADJUSTMENT_APPROVAL_MUTATION_FORBIDDEN';
 end if;
 return new;
end;
$guard$;
drop trigger if exists onexa_guard_adjustment_approval_instance on public.onexa_approval_instances;
create trigger onexa_guard_adjustment_approval_instance before insert or update or delete on public.onexa_approval_instances
for each row execute function onexa_private.guard_adjustment_approval_instance();
create or replace function onexa_private.guard_adjustment_approval_decision()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $guard$
begin
 if tg_op<>'INSERT' then
 if exists(select 1 from public.onexa_inventory_adjustment_documents l
 where l.document_id=old.document_id or exists(select 1 from public.onexa_approval_instances i where i.id=old.instance_id and i.document_id=l.document_id))
 then raise exception 'ONEXA_ADJUSTMENT_APPROVAL_MUTATION_FORBIDDEN'; end if;
 if tg_op='DELETE' then return old; end if;
 end if;
 if exists(select 1 from public.onexa_inventory_adjustment_documents l
 where l.document_id=new.document_id or exists(select 1 from public.onexa_approval_instances i where i.id=new.instance_id and i.document_id=l.document_id))
 then
 if tg_op='INSERT' and new.decision='approved' and new.actor_user_id=auth.uid()
 and onexa_private.has_adjustment_submission_permit(new.document_id,'decide')
 and exists(select 1 from public.onexa_approval_instances i where i.id=new.instance_id and i.document_id=new.document_id
 and i.tenant_id=new.tenant_id and i.status='active' and i.current_step_id=new.step_id and i.current_step_order=new.step_order)
 then return new; end if;
 raise exception 'ONEXA_ADJUSTMENT_APPROVAL_MUTATION_FORBIDDEN'; end if;
 return new;
end;
$guard$;
drop trigger if exists onexa_guard_adjustment_approval_decision on public.onexa_approval_decisions;
create trigger onexa_guard_adjustment_approval_decision before insert or update or delete on public.onexa_approval_decisions
for each row execute function onexa_private.guard_adjustment_approval_decision();
revoke all on function onexa_private.guard_adjustment_approval_instance() from public,anon,authenticated;
revoke all on function onexa_private.guard_adjustment_approval_decision() from public,anon,authenticated;

-- Cancellation is atomic with the original proposal release and any active
-- first-review instance. No general approval or posting is enabled.
create or replace function onexa_private.cancel_linked_adjustment_draft()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $cancel$
declare _doc uuid; _status text; _instance uuid; _old_setting text:=coalesce(current_setting('onexa.transition_authorized',true),'');
begin
 select document_id into _doc from public.onexa_inventory_adjustment_documents where proposal_id=new.id and tenant_id=new.tenant_id;
 if not found then return new; end if;
 perform pg_advisory_xact_lock(hashtextextended(new.tenant_id||':approval:'||_doc::text,0));
 select status into strict _status from public.onexa_business_documents where id=_doc and tenant_id=new.tenant_id for update;
 if _status in ('submitted','approved') then
 select id into strict _instance from public.onexa_approval_instances where document_id=_doc and tenant_id=new.tenant_id
 and status=(case when _status='submitted' then 'active' else 'awaiting_post' end) for update;
 if exists(select 1 from public.onexa_approval_decisions where instance_id=_instance and decision<>'approved') then raise exception 'ONEXA_ADJUSTMENT_LINKED_DRAFT_CANCEL_FAILED'; end if;
 elsif _status is distinct from 'draft' then raise exception 'ONEXA_ADJUSTMENT_LINKED_DRAFT_CANCEL_FAILED'; end if;
 insert into onexa_private.adjustment_submission_permits values(_doc,new.tenant_id,auth.uid(),txid_current(),'cancel');
 perform set_config('onexa.transition_authorized','true',true);
 update public.onexa_business_documents set status='cancelled',cancelled_by=new.cancelled_by,cancelled_at=new.cancelled_at
 where id=_doc and tenant_id=new.tenant_id and status=_status;
 if not found then raise exception 'ONEXA_ADJUSTMENT_LINKED_DRAFT_CANCEL_FAILED'; end if;
 if _instance is not null then
 update public.onexa_approval_instances set status='cancelled',completed_at=now(),updated_at=now()
 where id=_instance and tenant_id=new.tenant_id and status in ('active','awaiting_post');
 if not found then raise exception 'ONEXA_ADJUSTMENT_LINKED_DRAFT_CANCEL_FAILED'; end if;
 end if;
 delete from onexa_private.adjustment_submission_permits where document_id=_doc and transaction_id=txid_current();
 perform set_config('onexa.transition_authorized',_old_setting,true);
 return new;
end;
$cancel$;
drop trigger if exists onexa_cancel_linked_adjustment_draft on public.onexa_inventory_adjustment_proposals;
create trigger onexa_cancel_linked_adjustment_draft after update of cancelled_at on public.onexa_inventory_adjustment_proposals
for each row when(old.cancelled_at is null and new.cancelled_at is not null)
execute function onexa_private.cancel_linked_adjustment_draft();

create or replace function public.onexa_create_inventory_adjustment_draft(_proposal_id uuid)
returns uuid language plpgsql security definer set search_path=pg_catalog,public as $create$
declare _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id();
 _hid uuid; _h public.onexa_inventory_adjustment_handoffs%rowtype; _e jsonb;
 _doc uuid:=gen_random_uuid(); _line uuid:=gen_random_uuid(); _existing uuid; _amount numeric(20,4); _dimensions jsonb;
begin
 -- This rechecks both create permissions, uncancelled reviewed status, locks,
 -- exact stock and workflow evidence and same preparer on an existing handoff.
 _hid:=public.onexa_prepare_inventory_adjustment_handoff(_proposal_id);
 select * into strict _h from public.onexa_inventory_adjustment_handoffs where id=_hid and tenant_id=_tenant;
 _e:=_h.source_envelope; _amount:=(_e->>'gross_total')::numeric;
 select document_id into _existing from public.onexa_inventory_adjustment_documents where handoff_id=_hid and tenant_id=_tenant;
 if found then
 if not exists(select 1 from public.onexa_business_documents d join public.onexa_inventory_adjustment_documents l on l.document_id=d.id
 join public.onexa_business_document_lines x on x.id=l.line_id and x.document_id=d.id
 where d.id=_existing and d.tenant_id=_tenant and d.status='draft' and d.posted_journal_id is null
 and d.source_snapshot=_e||jsonb_build_object('handoff_id',_hid) and x.net_amount=_amount and x.gross_amount=_amount)
 then raise exception 'ONEXA_ADJUSTMENT_DRAFT_RECEIPT_INVALID'; end if;
 return _existing;
 end if;
 if not exists(select 1 from public.onexa_legal_entities where id=(_e->>'legal_entity_id')::uuid and tenant_id=_tenant and is_active)
 or not exists(select 1 from public.onexa_branches where id=(_e->>'branch_id')::uuid and tenant_id=_tenant and legal_entity_id=(_e->>'legal_entity_id')::uuid and is_active)
 or not exists(select 1 from public.inventory_items where id=(_e->>'item_id')::uuid and tenant_id=_tenant and is_active)
 or not exists(select 1 from public.inventory_warehouses where id=(_e->>'warehouse_id')::uuid and tenant_id=_tenant and is_active)
 then raise exception 'ONEXA_ADJUSTMENT_DRAFT_MASTER_INVALID'; end if;
 _dimensions:=jsonb_build_object('legalEntity',_e->>'legal_entity_id','branch',_e->>'branch_id','warehouse',_e->>'warehouse_id','item',_e->>'item_id');
 insert into public.onexa_inventory_adjustment_documents(handoff_id,proposal_id,tenant_id,document_id,line_id,created_by)
 values(_hid,_proposal_id,_tenant,_doc,_line,_actor);
 insert into public.onexa_business_documents(id,tenant_id,legal_entity_id,branch_id,module_key,document_type,document_number,
 document_date,accounting_date,status,revision,currency,origin,subtotal,discount_total,tax_total,gross_total,dimensions,source_snapshot,memo,created_by)
 values(_doc,_tenant,(_e->>'legal_entity_id')::uuid,(_e->>'branch_id')::uuid,'inventory','inventory_adjustment','IA-'||_doc::text,
 (_e->>'accounting_date')::date,(_e->>'accounting_date')::date,'draft',1,_e->>'currency','native',_amount,0,0,_amount,
 _dimensions,_e||jsonb_build_object('handoff_id',_hid),_e->>'reason',_actor);
 insert into public.onexa_business_document_lines(id,tenant_id,document_id,line_number,item_id,warehouse_id,description,
 quantity,unit_price,discount_amount,net_amount,tax_amount,gross_amount,dimensions)
 values(_line,_tenant,_doc,1,(_e->>'item_id')::uuid,(_e->>'warehouse_id')::uuid,'Inventory count adjustment (review only)',
 abs((_e->>'quantity_delta')::numeric),(_e->>'movement_unit_cost')::numeric,0,_amount,0,_amount,_dimensions);
 return _doc;
end;
$create$;
-- Explicit maker submission; revalidate the same handoff under its locks.
-- Actual Gate63 creates the instance; verify exact snapshot before committing.
create or replace function public.onexa_submit_inventory_adjustment_draft(_proposal_id uuid)
returns uuid language plpgsql security definer set search_path=pg_catalog,public as $submit$
declare _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id(); _hid uuid; _doc uuid;
 _h public.onexa_inventory_adjustment_handoffs%rowtype;
 _d public.onexa_business_documents%rowtype; _i public.onexa_approval_instances%rowtype;
 _old_setting text:=coalesce(current_setting('onexa.transition_authorized',true),'');
 _old_reason text:=coalesce(current_setting('onexa.transition_reason',true),'');
begin
 if _actor is null or nullif(_tenant,'') is null
 or onexa_private.has_module_action(_actor,'inventory','submit') is not true
 or onexa_private.has_module_action(_actor,'finance','submit') is not true
 then raise exception 'ONEXA_ADJUSTMENT_SUBMISSION_FORBIDDEN'; end if;
 _hid:=public.onexa_prepare_inventory_adjustment_handoff(_proposal_id);
 select * into strict _h from public.onexa_inventory_adjustment_handoffs where id=_hid and tenant_id=_tenant;
 select document_id into _doc from public.onexa_inventory_adjustment_documents
 where handoff_id=_hid and proposal_id=_proposal_id and tenant_id=_tenant and created_by=_actor;
 if not found then raise exception 'ONEXA_ADJUSTMENT_DRAFT_REQUIRED'; end if;
 perform pg_advisory_xact_lock(hashtextextended(_tenant||':approval:'||_doc::text,0));
 select * into strict _d from public.onexa_business_documents where id=_doc and tenant_id=_tenant for update;
 if _d.created_by is distinct from _actor or _d.document_type is distinct from 'inventory_adjustment'
 or _d.status not in ('draft','submitted') or _d.posted_journal_id is not null
 or _d.source_snapshot is distinct from _h.source_envelope||jsonb_build_object('handoff_id',_hid)
 then raise exception 'ONEXA_ADJUSTMENT_DRAFT_RECEIPT_INVALID'; end if;
 if _d.status='draft' then
 if public.onexa_create_inventory_adjustment_draft(_proposal_id) is distinct from _doc
 or exists(select 1 from public.onexa_approval_instances where document_id=_doc)
 then raise exception 'ONEXA_ADJUSTMENT_DRAFT_RECEIPT_INVALID'; end if;
 insert into onexa_private.adjustment_submission_permits values(_doc,_tenant,_actor,txid_current(),'submit');
 if public.onexa_transition_business_document(_doc,'submitted','dedicated inventory adjustment submission') is distinct from 'submitted'
 then raise exception 'ONEXA_ADJUSTMENT_SUBMISSION_FAILED'; end if;
 delete from onexa_private.adjustment_submission_permits where document_id=_doc and transaction_id=txid_current();
 perform set_config('onexa.transition_authorized',_old_setting,true);
 perform set_config('onexa.transition_reason',_old_reason,true);
 end if;
 select * into strict _i from public.onexa_approval_instances where document_id=_doc and tenant_id=_tenant for update;
 if _i.status is distinct from 'active' or _i.workflow_id is distinct from _h.workflow_id
 or _i.workflow_version is distinct from _h.workflow_version or _i.workflow_snapshot is distinct from _h.workflow_snapshot
 or _i.started_by is distinct from _actor
 or _i.current_step_id is distinct from (_h.workflow_snapshot->'steps'->0->>'id')::uuid
 or _i.current_step_order is distinct from (_h.workflow_snapshot->'steps'->0->>'step_order')::integer
 or exists(select 1 from public.onexa_approval_decisions where instance_id=_i.id)
 or not exists(select 1 from public.onexa_business_documents where id=_doc and status='submitted' and submitted_by=_actor and posted_journal_id is null)
 then raise exception 'ONEXA_ADJUSTMENT_SUBMISSION_RECEIPT_INVALID'; end if;
 return _i.id;
end;
$submit$;
-- Named review/approval only; no generic decision, no posting.
-- Lock order matches submission/cancellation: proposal -> stock/evidence ->
-- workflow -> approval advisory lock -> document -> instance.
create or replace function public.onexa_approve_inventory_adjustment_step(_proposal_id uuid,_step_id uuid,_note text)
returns text language plpgsql security definer set search_path=pg_catalog,public as $decision$
declare _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id();
 _p public.onexa_inventory_adjustment_proposals%rowtype; _h public.onexa_inventory_adjustment_handoffs%rowtype;
 _l public.onexa_inventory_adjustment_documents%rowtype; _w public.onexa_approval_workflows%rowtype;
 _d public.onexa_business_documents%rowtype; _i public.onexa_approval_instances%rowtype;
 _steps jsonb; _e jsonb; _step jsonb; _next jsonb; _n integer; _status text;
 _old_setting text:=coalesce(current_setting('onexa.transition_authorized',true),'');
 _old_reason text:=coalesce(current_setting('onexa.transition_reason',true),'');
begin
 if _actor is null or nullif(_tenant,'') is null or onexa_private.is_active_member(_actor) is not true
 or onexa_private.has_module_action(_actor,'finance','approve') is not true
 or onexa_private.has_module_action(_actor,'inventory','approve') is not true
 or onexa_private.has_module_action(_actor,'finance','create') is not true
 or onexa_private.has_module_action(_actor,'finance','read') is not true
 or onexa_private.has_module_action(_actor,'inventory','read') is not true
 or onexa_private.has_module_action(_actor,'sales','read') is not true
 or onexa_private.has_module_action(_actor,'procurement','read') is not true
 then raise exception 'ONEXA_ADJUSTMENT_STEP_FORBIDDEN'; end if;
 if _step_id is null or nullif(btrim(_note),'') is null or length(_note)>1000 then raise exception 'ONEXA_ADJUSTMENT_STEP_INPUT_INVALID'; end if;
 select * into _p from public.onexa_inventory_adjustment_proposals where id=_proposal_id and tenant_id=_tenant for update;
 if not found then raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_NOT_FOUND'; end if;
 if _p.cancelled_at is not null or _p.status is distinct from 'reviewed' then raise exception 'ONEXA_ADJUSTMENT_REVIEW_REQUIRED'; end if;
 select * into strict _l from public.onexa_inventory_adjustment_documents where proposal_id=_p.id and tenant_id=_tenant;
 select * into strict _h from public.onexa_inventory_adjustment_handoffs where id=_l.handoff_id and tenant_id=_tenant;
 if _actor in (_p.submitted_by,_l.created_by) then raise exception 'ONEXA_ADJUSTMENT_STEP_FORBIDDEN'; end if;
 _e:=onexa_private.inventory_adjustment_proposal_evidence(_p.review_id,_p.period_code,_p.accounting_date,_p.offset_account_code,_p.reason);
 if _e is distinct from _p.evidence then raise exception 'ONEXA_ADJUSTMENT_PREVIEW_CHANGED'; end if;
 select * into _w from public.onexa_approval_workflows where id=_h.workflow_id and tenant_id=_tenant and is_active and process_key='inventory_adjustment' for share;
 if not found then raise exception 'ONEXA_ADJUSTMENT_WORKFLOW_CHANGED'; end if;
 perform 1 from public.onexa_approval_workflow_steps where workflow_id=_w.id and tenant_id=_tenant order by step_order for share;
 select jsonb_agg(to_jsonb(s) order by s.step_order) into _steps from public.onexa_approval_workflow_steps s where workflow_id=_w.id and tenant_id=_tenant;
 if to_jsonb(_w)||jsonb_build_object('steps',_steps) is distinct from _h.workflow_snapshot
 or jsonb_array_length(_steps) is distinct from 3 then raise exception 'ONEXA_ADJUSTMENT_WORKFLOW_CHANGED'; end if;
 perform pg_advisory_xact_lock(hashtextextended(_tenant||':approval:'||_l.document_id::text,0));
 select * into strict _d from public.onexa_business_documents where id=_l.document_id and tenant_id=_tenant for update;
 select * into strict _i from public.onexa_approval_instances where document_id=_d.id and tenant_id=_tenant for update;
 if _d.status is distinct from 'submitted' or _d.posted_journal_id is not null
 or _d.source_snapshot is distinct from _h.source_envelope||jsonb_build_object('handoff_id',_h.id)
 or _i.status is distinct from 'active' or _i.workflow_id is distinct from _h.workflow_id
 or _i.workflow_version is distinct from _h.workflow_version or _i.workflow_snapshot is distinct from _h.workflow_snapshot
 or _i.current_step_id is distinct from _step_id then raise exception 'ONEXA_ADJUSTMENT_STEP_CHANGED'; end if;
 _n:=case when _step_id=(_steps->0->>'id')::uuid then 0 when _step_id=(_steps->1->>'id')::uuid then 1 else -1 end;
 if _n<0 then raise exception 'ONEXA_ADJUSTMENT_STEP_CHANGED'; end if;
 _step:=_steps->_n; _next:=_steps->(_n+1);
 if _actor is distinct from (_step->>'assignee_user_id')::uuid
 or _i.current_step_order is distinct from (_step->>'step_order')::integer
 or _step->>'action_key' is distinct from (case when _n=0 then 'review' else 'approve' end)
 then raise exception 'ONEXA_ADJUSTMENT_STEP_FORBIDDEN'; end if;
 if (select count(*) from public.onexa_approval_decisions where instance_id=_i.id)<>_n
 or (_n=1 and not exists(select 1 from public.onexa_approval_decisions d where d.instance_id=_i.id and d.tenant_id=_tenant
 and d.document_id=_d.id and d.step_id=(_steps->0->>'id')::uuid and d.actor_user_id=(_steps->0->>'assignee_user_id')::uuid
 and d.step_snapshot=_steps->0 and d.decision='approved'))
 then raise exception 'ONEXA_ADJUSTMENT_STEP_HISTORY_INVALID'; end if;
 insert into onexa_private.adjustment_submission_permits values(_d.id,_tenant,_actor,txid_current(),'decide');
 _status:=public.onexa_transition_business_document(_d.id,'approved',btrim(_note));
 delete from onexa_private.adjustment_submission_permits where document_id=_d.id and transaction_id=txid_current();
 perform set_config('onexa.transition_authorized',_old_setting,true);
 perform set_config('onexa.transition_reason',_old_reason,true);
 if _status is distinct from (case when _n=0 then 'submitted' else 'approved' end)
 or not exists(select 1 from public.onexa_approval_instances i where i.id=_i.id and i.tenant_id=_tenant
 and i.status=(case when _n=0 then 'active' else 'awaiting_post' end) and i.current_step_id=(_next->>'id')::uuid
 and i.current_step_order=(_next->>'step_order')::integer and i.workflow_snapshot=_h.workflow_snapshot)
 or (select count(*) from public.onexa_approval_decisions where instance_id=_i.id)<>_n+1
 or not exists(select 1 from public.onexa_approval_decisions d where d.instance_id=_i.id and d.tenant_id=_tenant
 and d.document_id=_d.id and d.step_id=_step_id and d.actor_user_id=_actor and d.step_snapshot=_step and d.decision='approved' and d.reason=btrim(_note))
 or not exists(select 1 from public.onexa_business_documents where id=_d.id and status=_status and posted_journal_id is null)
 then raise exception 'ONEXA_ADJUSTMENT_STEP_RECEIPT_INVALID'; end if;
 return _status;
end;
$decision$;
revoke all on function public.onexa_approve_inventory_adjustment_step(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.onexa_approve_inventory_adjustment_step(uuid,uuid,text) to authenticated;
revoke all on function public.onexa_submit_inventory_adjustment_draft(uuid) from public,anon,authenticated;
grant execute on function public.onexa_submit_inventory_adjustment_draft(uuid) to authenticated;
revoke all on function onexa_private.guard_adjustment_document_draft() from public,anon,authenticated;
revoke all on function onexa_private.guard_adjustment_document_line() from public,anon,authenticated;
revoke all on function onexa_private.cancel_linked_adjustment_draft() from public,anon,authenticated;
revoke all on function public.onexa_create_inventory_adjustment_draft(uuid) from public,anon,authenticated;
grant execute on function public.onexa_create_inventory_adjustment_draft(uuid) to authenticated;
commit;
