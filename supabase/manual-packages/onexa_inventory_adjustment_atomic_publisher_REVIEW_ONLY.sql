-- REVIEW ONLY / PRIVATE ENGINE. No authenticated EXECUTE grant.
-- This package is exercised only in disposable SQL tests with actual Gate64.
-- Do not deploy to production. Scope hold stays in place until public
-- lifecycle/read models, replay/reversal and Staging acceptance are complete.
begin;
do $preflight$
begin
 if to_regprocedure('onexa_private.inventory_adjustment_publish_contract(uuid)') is null
 or to_regprocedure('onexa_private.finalize_approval_posting()') is null
 or not exists(select 1 from pg_trigger where tgrelid='public.onexa_business_documents'::regclass
 and tgname='onexa_finalize_approval_posting' and tgenabled='O' and not tgisinternal)
 then raise exception 'ONEXA_ADJUSTMENT_ATOMIC_FOUNDATION_REQUIRED'; end if;
end;
$preflight$;
alter table onexa_private.adjustment_submission_permits drop constraint adjustment_submission_permits_operation_check;
alter table onexa_private.adjustment_submission_permits add constraint adjustment_submission_permits_operation_check
 check(operation in ('submit','cancel','decide','post'));
create table if not exists onexa_private.inventory_adjustment_post_receipts(
 proposal_id uuid primary key references public.onexa_inventory_adjustment_proposals(id),
 document_id uuid not null unique references public.onexa_business_documents(id),
 movement_id uuid not null unique references public.onexa_inventory_movements(id),
 journal_id uuid not null unique references public.onexa_journal_headers(id),
 approval_instance_id uuid not null unique references public.onexa_approval_instances(id),
 tenant_id text not null,posted_by uuid not null,posted_at timestamptz not null default clock_timestamp(),
 contract jsonb not null check(jsonb_typeof(contract)='object')
);
revoke all on onexa_private.inventory_adjustment_post_receipts from public,anon,authenticated;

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
 if old.document_type='inventory_adjustment' and old.status='approved' and new.status='posted'
 and _p.status='reviewed' and _p.cancelled_at is null
 and onexa_private.has_adjustment_submission_permit(old.id,'post')
 and new.posted_by=auth.uid() and new.posted_at is not null and new.posted_journal_id is not null
 and new.posting_error is null
 and (to_jsonb(new)-array['status','posted_by','posted_at','posted_journal_id','posting_error','updated_at'])=
     (to_jsonb(old)-array['status','posted_by','posted_at','posted_journal_id','posting_error','updated_at'])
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
 if tg_op='UPDATE' and old.status='awaiting_post' and new.status='completed'
 and onexa_private.has_adjustment_submission_permit(old.document_id,'post')
 and new.completed_at is not null
 and (to_jsonb(new)-array['status','completed_at','updated_at'])=(to_jsonb(old)-array['status','completed_at','updated_at'])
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
 if tg_op='INSERT' and new.decision='posted' and new.actor_user_id=auth.uid()
 and onexa_private.has_adjustment_submission_permit(new.document_id,'post')
 and exists(select 1 from public.onexa_approval_instances i join public.onexa_business_documents d on d.id=i.document_id
 where i.id=new.instance_id and i.document_id=new.document_id and i.tenant_id=new.tenant_id
 and i.status='awaiting_post' and i.current_step_id=new.step_id and i.current_step_order=new.step_order
 and d.status='posted' and d.posted_by=auth.uid() and new.reason='journal:'||d.posted_journal_id::text)
 then return new; end if;
 if tg_op='INSERT' and new.decision='approved' and new.actor_user_id=auth.uid()
 and onexa_private.has_adjustment_submission_permit(new.document_id,'decide')
 and exists(select 1 from public.onexa_approval_instances i where i.id=new.instance_id and i.document_id=new.document_id
 and i.tenant_id=new.tenant_id and i.status='active' and i.current_step_id=new.step_id and i.current_step_order=new.step_order)
 then return new; end if;
 raise exception 'ONEXA_ADJUSTMENT_APPROVAL_MUTATION_FORBIDDEN'; end if;
 return new;
end;
$guard$;

-- Only the private transaction-bound permit may insert the reserved source.
-- Updates/deletes remain denied, including GL-only reversal of the original.
create or replace function onexa_private.guard_unreleased_inventory_adjustment_journal()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $guard$
begin
 if tg_op<>'INSERT' then
 if old.source_document_type='inventory_adjustment' or exists(
 select 1 from public.onexa_inventory_adjustment_documents l
 where l.tenant_id=old.tenant_id and l.document_id::text=lower(btrim(old.source_document_id)))
 then raise exception 'ONEXA_ADJUSTMENT_ATOMIC_PUBLISHER_REQUIRED'; end if;
 if tg_op='DELETE' then return old; end if;
 end if;
 if new.source_document_type='inventory_adjustment' then
 if tg_op='INSERT' and exists(
 select 1 from public.onexa_inventory_adjustment_documents l
 join public.onexa_business_documents d on d.id=l.document_id and d.tenant_id=l.tenant_id
 where l.tenant_id=new.tenant_id and l.document_id::text=new.source_document_id
 and d.status='approved' and d.posted_journal_id is null and d.document_type='inventory_adjustment'
 and d.legal_entity_id=new.legal_entity_id and d.currency=new.currency
 and d.revision=new.source_revision and d.accounting_date=new.accounting_date
 and d.gross_total=new.total_debit and new.total_debit=new.total_credit
 and new.posted_by=auth.uid()
 and onexa_private.has_adjustment_submission_permit(d.id,'post'))
 then return new; end if;
 raise exception 'ONEXA_ADJUSTMENT_ATOMIC_PUBLISHER_REQUIRED';
 end if;
 if exists(select 1 from public.onexa_inventory_adjustment_documents l
 where l.tenant_id=new.tenant_id and l.document_id::text=lower(btrim(new.source_document_id)))
 then raise exception 'ONEXA_ADJUSTMENT_ATOMIC_PUBLISHER_REQUIRED'; end if;
 return new;
end;
$guard$;

create or replace function onexa_private.guard_posted_adjustment_cancellation()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $guard$
begin
 if new.cancelled_at is distinct from old.cancelled_at and exists(
 select 1 from onexa_private.inventory_adjustment_post_receipts r where r.proposal_id=old.id and r.tenant_id=old.tenant_id)
 then raise exception 'ONEXA_POSTED_ADJUSTMENT_COMPENSATION_REQUIRED'; end if;
 return new;
end;
$guard$;
revoke all on function onexa_private.guard_posted_adjustment_cancellation() from public,anon,authenticated;
drop trigger if exists onexa_guard_posted_adjustment_cancellation on public.onexa_inventory_adjustment_proposals;
create trigger onexa_guard_posted_adjustment_cancellation before update of cancelled_at on public.onexa_inventory_adjustment_proposals
for each row execute function onexa_private.guard_posted_adjustment_cancellation();

-- Historical replay must validate the immutable receipt, not recalculate
-- from today's stock or require a historical fiscal period to remain open.
create or replace function onexa_private.verify_inventory_adjustment_post_receipt(_proposal_id uuid)
returns uuid language plpgsql security invoker set search_path=pg_catalog,public as $verify$
declare _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id();
 _p public.onexa_inventory_adjustment_proposals%rowtype;
 _r onexa_private.inventory_adjustment_post_receipts%rowtype;
 _l public.onexa_inventory_adjustment_documents%rowtype;
 _h public.onexa_inventory_adjustment_handoffs%rowtype;
 _d public.onexa_business_documents%rowtype;
 _i public.onexa_approval_instances%rowtype;
 _j public.onexa_journal_headers%rowtype;
 _c jsonb; _steps jsonb; _step jsonb; _lines jsonb; _expected_lines jsonb; _dimensions jsonb;
 _q numeric; _v numeric; _unit numeric; _idx integer;
begin
 if _actor is null or nullif(_tenant,'') is null or onexa_private.is_active_member(_actor) is not true
 or onexa_private.has_module_action(_actor,'finance','post') is not true
 or onexa_private.has_module_action(_actor,'inventory','post') is not true
 or onexa_private.has_module_action(_actor,'finance','read') is not true
 or onexa_private.has_module_action(_actor,'inventory','read') is not true
 or onexa_private.has_module_action(_actor,'sales','read') is not true
 or onexa_private.has_module_action(_actor,'procurement','read') is not true
 then raise exception 'ONEXA_ADJUSTMENT_REPLAY_FORBIDDEN'; end if;
 select * into _p from public.onexa_inventory_adjustment_proposals where id=_proposal_id and tenant_id=_tenant for update;
 if not found then raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_NOT_FOUND'; end if;
 select * into _r from onexa_private.inventory_adjustment_post_receipts where proposal_id=_p.id and tenant_id=_tenant for share;
 if not found then return null; end if;
 -- Same original poster only, with live rights. No new approvals or posting.
 if _r.posted_by is distinct from _actor then raise exception 'ONEXA_ADJUSTMENT_REPLAY_FORBIDDEN'; end if;
 select * into strict _l from public.onexa_inventory_adjustment_documents where proposal_id=_p.id and tenant_id=_tenant for share;
 select * into strict _h from public.onexa_inventory_adjustment_handoffs where id=_l.handoff_id and tenant_id=_tenant for share;
 select * into strict _d from public.onexa_business_documents where id=_r.document_id and tenant_id=_tenant for share;
 select * into strict _i from public.onexa_approval_instances where id=_r.approval_instance_id and tenant_id=_tenant for share;
 select * into strict _j from public.onexa_journal_headers where id=_r.journal_id and tenant_id=_tenant for share;
 _c:=_r.contract; _steps:=_h.workflow_snapshot->'steps';
 _q:=(_c->>'quantity_delta')::numeric; _v:=(_c->>'value_delta')::numeric; _unit:=(_c->>'unit_cost')::numeric;
 if _p.status is distinct from 'reviewed' or _p.cancelled_at is not null
 or _l.document_id is distinct from _r.document_id or _h.proposal_id is distinct from _p.id
 or _c->>'contract' is distinct from 'inventory-adjustment-publish-v1'
 or _c->>'tenant_id' is distinct from _tenant or _c->>'proposal_id' is distinct from _p.id::text
 or _c->>'handoff_id' is distinct from _h.id::text or _c->>'document_id' is distinct from _d.id::text
 or _c->>'line_id' is distinct from _l.line_id::text or _c->>'approval_instance_id' is distinct from _i.id::text
 or _c->>'actor_id' is distinct from _actor::text
 or _c->>'legal_entity_id' is distinct from _p.legal_entity_id::text
 or _c->>'branch_id' is distinct from _p.branch_id::text or _c->>'warehouse_id' is distinct from _p.warehouse_id::text
 or _c->>'item_id' is distinct from _p.item_id::text or _c->>'currency' is distinct from _p.currency
 or _c->>'accounting_date' is distinct from _p.accounting_date::text or _c->>'period_code' is distinct from _p.period_code
 or _q is null or _v is null or _unit is null or _q=0 or _v=0 or sign(_q)<>sign(_v)
 or _q is distinct from (_h.source_envelope->>'quantity_delta')::numeric
 or _v is distinct from (_h.source_envelope->>'value_delta')::numeric
 or _unit is distinct from (_h.source_envelope->>'movement_unit_cost')::numeric
 or _unit is distinct from round(abs(_v/_q),6)
 or _c->>'movement_type' is distinct from (case when _q<0 then 'adjustment_out' else 'adjustment_in' end)
 or (_c->>'before_quantity')::numeric is distinct from (_h.source_envelope->>'before_quantity')::numeric
 or (_c->>'before_value')::numeric is distinct from (_h.source_envelope->>'before_value')::numeric
 or (_c->>'after_quantity')::numeric is distinct from (_h.source_envelope->>'after_quantity')::numeric
 or (_c->>'after_value')::numeric is distinct from (_h.source_envelope->>'after_value')::numeric
 or (_c->>'before_quantity')::numeric+_q is distinct from (_c->>'after_quantity')::numeric
 or (_c->>'before_value')::numeric+_v is distinct from (_c->>'after_value')::numeric
 then raise exception 'ONEXA_ADJUSTMENT_REPLAY_RECEIPT_INVALID'; end if;
 if _d.status is distinct from 'posted' or _d.document_type is distinct from 'inventory_adjustment'
 or _d.module_key is distinct from 'inventory' or _d.revision is distinct from 1
 or _d.posted_journal_id is distinct from _j.id or _d.posted_by is distinct from _actor or _d.posted_at is null
 or _d.legal_entity_id is distinct from _p.legal_entity_id or _d.branch_id is distinct from _p.branch_id
 or _d.currency is distinct from _p.currency or _d.accounting_date is distinct from _p.accounting_date
 or _d.gross_total is distinct from abs(_v) or _d.subtotal is distinct from abs(_v)
 or _d.tax_total is distinct from 0::numeric or _d.discount_total is distinct from 0::numeric
 or _d.source_snapshot is distinct from _h.source_envelope||jsonb_build_object('handoff_id',_h.id)
 or _i.document_id is distinct from _d.id or _i.status is distinct from 'completed' or _i.completed_at is null
 or _i.workflow_id is distinct from _h.workflow_id or _i.workflow_version is distinct from _h.workflow_version
 or _i.workflow_snapshot is distinct from _h.workflow_snapshot or jsonb_array_length(_steps) is distinct from 3
 or _i.current_step_id is distinct from (_steps->2->>'id')::uuid
 or _actor is distinct from (_steps->2->>'assignee_user_id')::uuid
 or _i.current_step_order is distinct from (_steps->2->>'step_order')::integer
 or _i.started_by is distinct from _l.created_by
 or (select count(*) from public.onexa_approval_decisions where instance_id=_i.id)<>3
 then raise exception 'ONEXA_ADJUSTMENT_REPLAY_RECEIPT_INVALID'; end if;
 perform 1 from public.onexa_approval_decisions where instance_id=_i.id order by id for share;
 for _idx in 0..2 loop
 _step:=_steps->_idx;
 if not exists(select 1 from public.onexa_approval_decisions x where x.instance_id=_i.id and x.tenant_id=_tenant
 and x.document_id=_d.id and x.step_id=(_step->>'id')::uuid and x.step_order=(_step->>'step_order')::integer
 and x.actor_user_id=(_step->>'assignee_user_id')::uuid and x.step_snapshot=_step
 and x.decision=(case when _idx=2 then 'posted' else 'approved' end)
 and (case when _idx=2 then x.reason='journal:'||_j.id::text else nullif(btrim(x.reason),'') is not null end))
 then raise exception 'ONEXA_ADJUSTMENT_REPLAY_RECEIPT_INVALID'; end if;
 end loop;
 if _j.legal_entity_id is distinct from _p.legal_entity_id or _j.source_document_type is distinct from 'inventory_adjustment'
 or _j.source_document_id is distinct from _d.id::text or _j.source_revision is distinct from 1
 or _j.state is distinct from 'posted' or _j.reversal_journal_id is not null
 or _j.accounting_date is distinct from _p.accounting_date or _j.currency is distinct from _p.currency
 or _j.posted_by is distinct from _actor or _j.total_debit is distinct from abs(_v) or _j.total_credit is distinct from abs(_v)
 or _j.source_snapshot is distinct from jsonb_build_object('posting_contract_version','inventory-adjustment-v1','contract',_c,'movement_id',_r.movement_id)
 or not exists(select 1 from public.onexa_fiscal_periods f where f.id=_j.fiscal_period_id and f.tenant_id=_tenant
 and f.legal_entity_id=_p.legal_entity_id and f.period_code=_p.period_code and _j.accounting_date between f.starts_on and f.ends_on)
 or (select count(*) from public.onexa_posting_registry where tenant_id=_tenant and source_document_id=_d.id::text)<>1
 or not exists(select 1 from public.onexa_posting_registry where tenant_id=_tenant and legal_entity_id=_p.legal_entity_id
 and source_document_type='inventory_adjustment' and source_document_id=_d.id::text and source_revision=1 and journal_id=_j.id
 and idempotency_key=concat_ws(':','onexa-posting-v1',_tenant,_p.legal_entity_id::text,'inventory_adjustment',_d.id::text,'1'))
 then raise exception 'ONEXA_ADJUSTMENT_REPLAY_RECEIPT_INVALID'; end if;
 perform 1 from public.onexa_journal_lines where journal_id=_j.id order by line_number for share;
 perform 1 from public.onexa_inventory_movements where source_document_id=_d.id and tenant_id=_tenant for share;
 perform 1 from public.onexa_business_document_lines where document_id=_d.id for share;
 _dimensions:=jsonb_build_object('legalEntity',_p.legal_entity_id,'branch',_p.branch_id,'warehouse',_p.warehouse_id,'item',_p.item_id);
 select jsonb_agg(jsonb_build_object('account_code',x->>'account_code','debit',(x->>'debit')::numeric,'credit',(x->>'credit')::numeric,'dimensions',_dimensions) order by ordinality)
 into _expected_lines from jsonb_array_elements(_h.source_envelope->'journal_lines') with ordinality as t(x,ordinality);
 select jsonb_agg(jsonb_build_object('account_code',account_code,'debit',debit,'credit',credit,'dimensions',dimensions) order by line_number)
 into _lines from public.onexa_journal_lines where journal_id=_j.id and tenant_id=_tenant;
 if _lines is distinct from _expected_lines or _lines is distinct from _c->'journal_lines'
 or jsonb_array_length(_lines) is distinct from 2
 or (select count(*) from public.onexa_journal_lines where journal_id=_j.id)<>2
 or (select count(*) from public.onexa_inventory_movements where source_document_id=_d.id and tenant_id=_tenant)<>1
 or not exists(select 1 from public.onexa_inventory_movements where id=_r.movement_id and tenant_id=_tenant
 and source_document_id=_d.id and source_document_line_id=_l.line_id and journal_id=_j.id and source_revision=1
 and legal_entity_id=_p.legal_entity_id and branch_id=_p.branch_id and warehouse_id=_p.warehouse_id and item_id=_p.item_id
 and valuation_currency=_p.currency and movement_type=_c->>'movement_type' and quantity_delta=_q and value_delta=_v and unit_cost=_unit and created_by=_actor)
 or (select count(*) from public.onexa_business_document_lines where document_id=_d.id)<>1
 or not exists(select 1 from public.onexa_business_document_lines where id=_l.line_id and tenant_id=_tenant and document_id=_d.id
 and item_id=_p.item_id and warehouse_id=_p.warehouse_id and quantity=abs(_q) and unit_price=_unit
 and net_amount=abs(_v) and gross_amount=abs(_v) and tax_amount=0 and discount_amount=0)
 then raise exception 'ONEXA_ADJUSTMENT_REPLAY_RECEIPT_INVALID'; end if;
 return _j.id;
end;
$verify$;
revoke all on function onexa_private.verify_inventory_adjustment_post_receipt(uuid) from public,anon,authenticated;

create or replace function onexa_private.post_inventory_adjustment_atomic(_proposal_id uuid)
returns uuid language plpgsql security invoker set search_path=pg_catalog,public as $post$
declare _c jsonb; _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id();
 _doc uuid; _line uuid; _inst uuid; _e uuid; _b uuid; _wh uuid; _item uuid; _currency text;
 _movement uuid; _journal uuid; _q numeric(20,6); _v numeric(20,4); _unit numeric(20,6);
 _after_q numeric(20,6); _after_v numeric(20,4); _date date; _snapshot jsonb; _actual_lines jsonb;
 _old_setting text:=coalesce(current_setting('onexa.transition_authorized',true),'');
 _old_reason text:=coalesce(current_setting('onexa.transition_reason',true),'');
begin
 -- The verifier locks the proposal first, serializing retries and first posts.
 _journal:=onexa_private.verify_inventory_adjustment_post_receipt(_proposal_id);
 if _journal is not null then return _journal; end if;
 _c:=onexa_private.inventory_adjustment_publish_contract(_proposal_id);
 _doc:=(_c->>'document_id')::uuid; _line:=(_c->>'line_id')::uuid; _inst:=(_c->>'approval_instance_id')::uuid;
 _e:=(_c->>'legal_entity_id')::uuid; _b:=(_c->>'branch_id')::uuid; _wh:=(_c->>'warehouse_id')::uuid;
 _item:=(_c->>'item_id')::uuid; _currency:=_c->>'currency'; _date:=(_c->>'accounting_date')::date;
 _q:=(_c->>'quantity_delta')::numeric; _v:=(_c->>'value_delta')::numeric; _unit:=(_c->>'unit_cost')::numeric;
 _after_q:=(_c->>'after_quantity')::numeric; _after_v:=(_c->>'after_value')::numeric;
 if public.onexa_can_post_business_document(_doc) is not true then raise exception 'ONEXA_ADJUSTMENT_GATE64_POST_FORBIDDEN'; end if;
 insert into onexa_private.adjustment_submission_permits values(_doc,_tenant,_actor,txid_current(),'post');
 update public.onexa_inventory_balances set quantity_on_hand=_after_q,inventory_value=_after_v,updated_at=clock_timestamp()
 where tenant_id=_tenant and legal_entity_id=_e and branch_id=_b and warehouse_id=_wh and item_id=_item and valuation_currency=_currency
 and quantity_on_hand=(_c->>'before_quantity')::numeric and inventory_value=(_c->>'before_value')::numeric;
 if not found then raise exception 'ONEXA_ADJUSTMENT_ATOMIC_BALANCE_CHANGED'; end if;
 insert into public.onexa_inventory_movements(tenant_id,legal_entity_id,branch_id,warehouse_id,item_id,valuation_currency,
 movement_type,quantity_delta,unit_cost,value_delta,source_document_id,source_document_line_id,source_revision,created_by,occurred_at)
 values(_tenant,_e,_b,_wh,_item,_currency,_c->>'movement_type',_q,_unit,_v,_doc,_line,1,_actor,clock_timestamp())
 returning id into _movement;
 _snapshot:=jsonb_build_object('posting_contract_version','inventory-adjustment-v1','contract',_c,'movement_id',_movement);
 _journal:=public.onexa_post_journal(_e,'inventory_adjustment',_doc::text,1,'approved',_snapshot,_date,
 _c->>'period_code',_currency,'Inventory count adjustment',_c->'journal_lines');
 if _journal is null then raise exception 'ONEXA_ADJUSTMENT_ATOMIC_JOURNAL_MISSING'; end if;
 update public.onexa_inventory_movements set journal_id=_journal where id=_movement and tenant_id=_tenant and journal_id is null;
 if not found then raise exception 'ONEXA_ADJUSTMENT_ATOMIC_MOVEMENT_LINK_FAILED'; end if;
 perform set_config('onexa.transition_authorized','true',true);
 perform set_config('onexa.transition_reason','posted_from_inventory_adjustment',true);
 update public.onexa_business_documents set status='posted',posted_by=_actor,posted_at=clock_timestamp(),
 posted_journal_id=_journal,posting_error=null where id=_doc and tenant_id=_tenant and status='approved';
 if not found then raise exception 'ONEXA_ADJUSTMENT_ATOMIC_DOCUMENT_FAILED'; end if;
 perform set_config('onexa.transition_authorized',_old_setting,true);
 perform set_config('onexa.transition_reason',_old_reason,true);
 -- Gate64 AFTER trigger must have completed the approval in this transaction.
 if not exists(select 1 from public.onexa_approval_instances where id=_inst and document_id=_doc and tenant_id=_tenant and status='completed')
 or (select count(*) from public.onexa_approval_decisions where instance_id=_inst)<>3
 or (select count(*) from public.onexa_approval_decisions where instance_id=_inst and tenant_id=_tenant
 and document_id=_doc and decision='posted' and actor_user_id=_actor and reason='journal:'||_journal::text)<>1
 then raise exception 'ONEXA_ADJUSTMENT_ATOMIC_APPROVAL_FAILED'; end if;
 select jsonb_agg(jsonb_build_object('account_code',account_code,'debit',debit,'credit',credit,'dimensions',dimensions) order by line_number)
 into _actual_lines from public.onexa_journal_lines where journal_id=_journal and tenant_id=_tenant;
 if _actual_lines is distinct from _c->'journal_lines'
 or not exists(select 1 from public.onexa_journal_headers where id=_journal and tenant_id=_tenant and legal_entity_id=_e
 and source_document_type='inventory_adjustment' and source_document_id=_doc::text and source_revision=1
 and accounting_date=_date and currency=_currency and state='posted' and reversal_journal_id is null
 and total_debit=abs(_v) and total_credit=abs(_v) and source_snapshot=_snapshot and posted_by=_actor)
 or not exists(select 1 from public.onexa_posting_registry where tenant_id=_tenant and legal_entity_id=_e
 and source_document_type='inventory_adjustment' and source_document_id=_doc::text and source_revision=1 and journal_id=_journal
 and idempotency_key=concat_ws(':','onexa-posting-v1',_tenant,_e::text,'inventory_adjustment',_doc::text,'1'))
 or not exists(select 1 from public.onexa_inventory_movements where id=_movement and tenant_id=_tenant and legal_entity_id=_e
 and branch_id=_b and warehouse_id=_wh and item_id=_item and valuation_currency=_currency and movement_type=_c->>'movement_type'
 and quantity_delta=_q and value_delta=_v and unit_cost=_unit and source_document_id=_doc and source_document_line_id=_line
 and source_revision=1 and journal_id=_journal and created_by=_actor)
 or not exists(select 1 from public.onexa_inventory_balances where tenant_id=_tenant and legal_entity_id=_e
 and branch_id=_b and warehouse_id=_wh and item_id=_item and valuation_currency=_currency and quantity_on_hand=_after_q and inventory_value=_after_v)
 then raise exception 'ONEXA_ADJUSTMENT_ATOMIC_RECEIPT_INVALID'; end if;
 insert into onexa_private.inventory_adjustment_post_receipts(proposal_id,document_id,movement_id,journal_id,approval_instance_id,tenant_id,posted_by,contract)
 values(_proposal_id,_doc,_movement,_journal,_inst,_tenant,_actor,_c);
 delete from onexa_private.adjustment_submission_permits where document_id=_doc and transaction_id=txid_current() and operation='post';
 if not found then raise exception 'ONEXA_ADJUSTMENT_ATOMIC_PERMIT_MISSING'; end if;
 return _journal;
end;
$post$;
revoke all on function onexa_private.post_inventory_adjustment_atomic(uuid) from public,anon,authenticated;
commit;
