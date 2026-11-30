-- REVIEW ONLY. Requires the private atomic publisher and exact replay package.
-- Keep the active proposal hold. Recorded movement agreement is not a physical
-- count, opening balance certificate, or production approval.
begin;
create or replace function onexa_private.inventory_adjustment_receipt_integrity(_proposal_id uuid)
returns uuid language plpgsql stable security invoker set search_path=pg_catalog,public as $verify$
declare _actor uuid; _tenant text:=onexa_private.claim_tenant_id();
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
 select * into _p from public.onexa_inventory_adjustment_proposals where id=_proposal_id and tenant_id=_tenant;
 if not found then raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_NOT_FOUND'; end if;
 select * into _r from onexa_private.inventory_adjustment_post_receipts where proposal_id=_p.id and tenant_id=_tenant;
 if not found then return null; end if;
 -- Historical actor is evidence, not the requesting reviewer.
 _actor:=_r.posted_by;
 select * into strict _l from public.onexa_inventory_adjustment_documents where proposal_id=_p.id and tenant_id=_tenant;
 select * into strict _h from public.onexa_inventory_adjustment_handoffs where id=_l.handoff_id and tenant_id=_tenant;
 select * into strict _d from public.onexa_business_documents where id=_r.document_id and tenant_id=_tenant;
 select * into strict _i from public.onexa_approval_instances where id=_r.approval_instance_id and tenant_id=_tenant;
 select * into strict _j from public.onexa_journal_headers where id=_r.journal_id and tenant_id=_tenant;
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
 or _d.created_by is distinct from _l.created_by or _d.approved_by is distinct from (_steps->1->>'assignee_user_id')::uuid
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
revoke all on function onexa_private.inventory_adjustment_receipt_integrity(uuid) from public,anon,authenticated;
-- Preserve the replay lock order and authorization, then invoke the same
-- snapshot verifier used by read-only reconciliation.
create or replace function onexa_private.verify_inventory_adjustment_post_receipt(_proposal_id uuid)
returns uuid language plpgsql security invoker set search_path=pg_catalog,public as $replay$
declare _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id();
 _p public.onexa_inventory_adjustment_proposals%rowtype; _r onexa_private.inventory_adjustment_post_receipts%rowtype;
 _l public.onexa_inventory_adjustment_documents%rowtype;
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
 if _r.posted_by is distinct from _actor then raise exception 'ONEXA_ADJUSTMENT_REPLAY_FORBIDDEN'; end if;
 select * into strict _l from public.onexa_inventory_adjustment_documents where proposal_id=_p.id and tenant_id=_tenant for share;
 perform 1 from public.onexa_inventory_adjustment_handoffs where id=_l.handoff_id and tenant_id=_tenant for share;
 perform 1 from public.onexa_business_documents where id=_r.document_id and tenant_id=_tenant for share;
 perform 1 from public.onexa_approval_instances where id=_r.approval_instance_id and tenant_id=_tenant for share;
 perform 1 from public.onexa_journal_headers where id=_r.journal_id and tenant_id=_tenant for share;
 perform 1 from public.onexa_approval_decisions where instance_id=_r.approval_instance_id order by id for share;
 perform 1 from public.onexa_journal_lines where journal_id=_r.journal_id order by line_number for share;
 perform 1 from public.onexa_inventory_movements where source_document_id=_r.document_id and tenant_id=_tenant for share;
 perform 1 from public.onexa_business_document_lines where document_id=_r.document_id for share;
 return onexa_private.inventory_adjustment_receipt_integrity(_p.id);
end;
$replay$;
revoke all on function onexa_private.verify_inventory_adjustment_post_receipt(uuid) from public,anon,authenticated;

-- Public diagnostic only: no receipt payload, no actor impersonation, no locks
-- or writes. Tenant scope and all four read grants are mandatory.
create or replace function public.onexa_inventory_adjustment_movement_verified(_movement_id uuid)
returns boolean language plpgsql stable security definer set search_path=pg_catalog,public as $diagnostic$
declare _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id();
 _r onexa_private.inventory_adjustment_post_receipts%rowtype;
begin
 if _actor is null or nullif(_tenant,'') is null or onexa_private.is_active_member(_actor) is not true
 or onexa_private.has_module_action(_actor,'finance','read') is not true
 or onexa_private.has_module_action(_actor,'inventory','read') is not true
 or onexa_private.has_module_action(_actor,'sales','read') is not true
 or onexa_private.has_module_action(_actor,'procurement','read') is not true
 then return false; end if;
 select * into _r from onexa_private.inventory_adjustment_post_receipts where movement_id=_movement_id and tenant_id=_tenant;
 if not found then return false; end if;
 return onexa_private.inventory_adjustment_receipt_integrity(_r.proposal_id) is not distinct from _r.journal_id;
exception when no_data_found or too_many_rows or data_exception then return false;
 when raise_exception then
 if sqlerrm='ONEXA_ADJUSTMENT_REPLAY_RECEIPT_INVALID' or sqlerrm='ONEXA_ADJUSTMENT_PROPOSAL_NOT_FOUND' then return false; end if;
 raise;
end;
$diagnostic$;
revoke all on function public.onexa_inventory_adjustment_movement_verified(uuid) from public,anon,authenticated;
grant execute on function public.onexa_inventory_adjustment_movement_verified(uuid) to authenticated;

create or replace view public.onexa_inventory_stock_rollforward
with (security_invoker=true) as
with scoped_movements as (
 select m.*,
   case when d.id is null or l.id is null or h.id is null
     or d.posted_journal_id is distinct from m.journal_id
     or d.revision is distinct from m.source_revision
     or d.currency is distinct from m.valuation_currency
     or d.status is distinct from 'posted'
     or h.state is distinct from 'posted' or h.reversal_journal_id is not null
     or h.source_document_type is distinct from d.document_type
     or h.source_document_id is distinct from d.id::text
     or h.source_revision is distinct from d.revision
     or h.currency is distinct from d.currency
     or h.accounting_date is distinct from d.accounting_date
     or m.unit_cost is distinct from round(abs(m.value_delta)/nullif(abs(m.quantity_delta),0),6)
     or not exists(select 1 from public.onexa_posting_registry r
       where r.journal_id=h.id and r.tenant_id=m.tenant_id and r.legal_entity_id=m.legal_entity_id
         and r.source_document_type=d.document_type and r.source_document_id=d.id::text
         and r.source_revision=d.revision
         and r.idempotency_key=concat_ws(':','onexa-posting-v1',m.tenant_id,m.legal_entity_id::text,
           d.document_type,d.id::text,d.revision::text))
     then 'invalid'
     when d.document_type='inventory_adjustment' then
       case when public.onexa_inventory_adjustment_movement_verified(m.id) is true then 'linked' else 'invalid' end
     when m.movement_type='receipt' and d.document_type in ('purchase_invoice','inventory_receipt')
       and m.quantity_delta=l.quantity and m.value_delta>=0 then 'linked'
     when m.movement_type='sale_issue' and d.document_type='sales_invoice'
       and m.quantity_delta=-l.quantity and m.value_delta<=0 then 'linked'
     when m.movement_type='adjustment_out' and d.document_type='inventory_issue'
       and m.quantity_delta=-l.quantity and m.value_delta<0 then 'linked'
     else 'unsupported' end evidence_status
 from public.onexa_inventory_movements m
 left join public.onexa_business_documents d on d.id=m.source_document_id
   and d.tenant_id=m.tenant_id and d.legal_entity_id=m.legal_entity_id and d.branch_id=m.branch_id
 left join public.onexa_business_document_lines l on l.id=m.source_document_line_id
   and l.document_id=m.source_document_id and l.tenant_id=m.tenant_id
   and l.item_id=m.item_id and l.warehouse_id=m.warehouse_id
 left join public.onexa_journal_headers h on h.id=m.journal_id
   and h.tenant_id=m.tenant_id and h.legal_entity_id=m.legal_entity_id
 where m.tenant_id=onexa_private.claim_tenant_id()
), movement_totals as (
 select tenant_id,legal_entity_id,branch_id,warehouse_id,item_id,valuation_currency,
   count(*) movement_count,
   sum(quantity_delta) movement_quantity,sum(value_delta) movement_value,
   count(*) filter(where evidence_status='invalid') invalid_movement_count,
   count(*) filter(where evidence_status='unsupported') unsupported_movement_count,
   count(*) filter(where movement_type='opening') opening_movement_count
 from scoped_movements group by tenant_id,legal_entity_id,branch_id,warehouse_id,item_id,valuation_currency
), balance_rows as (
 select * from public.onexa_inventory_balances where tenant_id=onexa_private.claim_tenant_id()
)
select coalesce(b.tenant_id,m.tenant_id) tenant_id,
 coalesce(b.legal_entity_id,m.legal_entity_id) legal_entity_id,
 coalesce(b.branch_id,m.branch_id) branch_id,
 coalesce(b.warehouse_id,m.warehouse_id) warehouse_id,
 coalesce(b.item_id,m.item_id) item_id,
 coalesce(b.valuation_currency,m.valuation_currency) valuation_currency,
 b.quantity_on_hand recorded_quantity,b.inventory_value recorded_value,
 m.movement_quantity,m.movement_value,
 b.quantity_on_hand-m.movement_quantity quantity_difference,
 b.inventory_value-m.movement_value value_difference,
 coalesce(m.movement_count,0) movement_count,
 coalesce(m.invalid_movement_count,0) invalid_movement_count,
 coalesce(m.unsupported_movement_count,0) unsupported_movement_count,
 coalesce(m.opening_movement_count,0) opening_movement_count,
 case when b.item_id is null then 'balance_missing'
      when m.item_id is null then 'movement_history_missing'
      when m.invalid_movement_count>0 then 'movement_evidence_invalid'
      when m.unsupported_movement_count>0 then 'movement_type_unverified'
      when b.quantity_on_hand is distinct from m.movement_quantity
        or b.inventory_value is distinct from m.movement_value then 'rollforward_difference'
      else 'recorded_movements_agree' end diagnostic_status,
 false as opening_balance_certified,false as physical_count_certified
from balance_rows b full outer join movement_totals m
 using(tenant_id,legal_entity_id,branch_id,warehouse_id,item_id,valuation_currency)
where auth.uid() is not null and onexa_private.is_active_member(auth.uid()) is true
 and onexa_private.has_module_action(auth.uid(),'inventory','read') is true
 and onexa_private.has_module_action(auth.uid(),'finance','read') is true
 and onexa_private.has_module_action(auth.uid(),'sales','read') is true
 and onexa_private.has_module_action(auth.uid(),'procurement','read') is true;
revoke all on public.onexa_inventory_stock_rollforward from public,anon,authenticated;
grant select on public.onexa_inventory_stock_rollforward to authenticated;

commit;
