-- Actual Gate35/G36 and strict B4; disposable synthetic parents only.
begin;
do $test$
declare
 e constant uuid:='a0000000-0000-4000-8000-000000000001';
 b constant uuid:='a0000000-0000-4000-8000-000000000002';
 item constant uuid:='a0000000-0000-4000-8000-000000009081';
 wh constant uuid:='a0000000-0000-4000-8000-000000009082';
 pur constant uuid:='a0000000-0000-4000-8000-000000009083';
 sale constant uuid:='a0000000-0000-4000-8000-000000009084';
 party constant uuid:='a0000000-0000-4000-8000-000000009085';
 maker constant uuid:='a0000000-0000-4000-8000-000000000011';
 reviewer constant uuid:='a0000000-0000-4000-8000-000000000012';
 j uuid;k uuid;
begin
 if current_database()<>'onexa_gate_test' then raise exception 'G35_G36_DISPOSABLE_ONLY'; end if;
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id',reviewer::text,true);
 insert into public.chart_of_accounts(tenant_id,code,category,account_type)
 values('tenant-smoke-A','G35-STOCK','assets','detail'),('tenant-smoke-A','G35-AR','assets','detail'),
 ('tenant-smoke-A','G35-AP','liabilities','detail'),('tenant-smoke-A','G35-REV','revenue','detail'),
 ('tenant-smoke-A','G35-COST','cost_of_revenue','detail');
 insert into public.onexa_account_role_mappings(tenant_id,legal_entity_id,account_role,account_code)
 values('tenant-smoke-A',e,'inventory','G35-STOCK'),('tenant-smoke-A',e,'accounts_receivable','G35-AR'),
 ('tenant-smoke-A',e,'accounts_payable','G35-AP'),('tenant-smoke-A',e,'sales_revenue','G35-REV'),
 ('tenant-smoke-A',e,'cost_of_goods_sold','G35-COST')
 on conflict(tenant_id,legal_entity_id,account_role) do update set account_code=excluded.account_code,is_active=true;
 insert into public.onexa_business_documents(id,tenant_id,legal_entity_id,branch_id,document_type,module_key,status,currency,accounting_date,gross_total,subtotal,created_by,party_id,party_type)
 values(pur,'tenant-smoke-A',e,b,'purchase_invoice','procurement','approved','SAR','2026-11-10',100,100,maker,party,'vendor'),
       (sale,'tenant-smoke-A',e,b,'sales_invoice','sales','approved','SAR','2026-11-11',80,80,maker,party,'customer');
 insert into public.onexa_business_document_lines(tenant_id,document_id,item_id,warehouse_id,quantity,unit_price,tax_amount,net_amount,gross_amount,account_role)
 values('tenant-smoke-A',pur,item,wh,10,10,0,100,100,'inventory'),
 ('tenant-smoke-A',sale,item,wh,4,20,0,80,80,'inventory');
 j:=public.onexa_post_purchase_invoice(pur,'2026-11');
 k:=public.onexa_post_sales_invoice(sale,'2026-11');
 if not exists(select 1 from public.onexa_inventory_balances where item_id=item and quantity_on_hand=6 and inventory_value=60)
 or not exists(select 1 from public.onexa_sales_inventory_reconciliation where document_id=sale and posted_inventory_cost=40 and reconciliation_status='reconciled')
 or not exists(select 1 from public.onexa_purchase_inventory_reconciliation where document_id=pur and reconciliation_status='reconciled')
 or public.onexa_post_sales_invoice(sale,'2026-11') is distinct from k then
  raise exception 'G35_G36_STOCK_COST_RECEIPT_FAILED'; end if;
 begin
  update public.onexa_journal_lines set account_code='G35-STOCK' where journal_id=k and line_number=1;
  if not exists(select 1 from public.onexa_sales_inventory_reconciliation where document_id=sale and reconciliation_status='journal_line_mismatch') then
   raise exception 'G35_WRONG_ACCOUNT_ACCEPTED'; end if;
  begin
   perform public.onexa_post_sales_invoice(sale,'2026-11');
   raise exception 'G35_CORRUPT_RETRY_ACCEPTED';
  exception when others then if sqlerrm<>'ONEXA_SALES_RECEIPT_INVALID' then raise; end if; end;
  raise exception 'G35_G36_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G35_G36_ROLLBACK_FIXTURE' then raise; end if; end;
 begin
  update public.onexa_inventory_movements set quantity_delta=9 where source_document_id=pur;
  if not exists(select 1 from public.onexa_purchase_inventory_reconciliation where document_id=pur and reconciliation_status='movement_line_mismatch') then
   raise exception 'G36_WRONG_QUANTITY_ACCEPTED'; end if;
  raise exception 'G35_G36_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G35_G36_ROLLBACK_FIXTURE' then raise; end if; end;
 begin
  perform public.onexa_reverse_journal(j,'2026-11-12','2026-11','synthetic reversal');
  raise exception 'G36_STOCKLESS_REVERSAL_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_INVOICE_STOCK_COMPENSATION_REQUIRED' then raise; end if; end;
end;
$test$;
rollback;
