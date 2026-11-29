-- REVIEW ONLY: current recorded stock vs recorded movements, never a
-- physical count, opening-balance certification or authorization to adjust.
begin;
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
