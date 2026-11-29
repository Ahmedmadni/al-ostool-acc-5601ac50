-- Actual strict B4 and Gate39 code, synthetic data only; rollback.
begin;
do $test$
declare
 e constant uuid:='a0000000-0000-4000-8000-000000000001';
 b constant uuid:='a0000000-0000-4000-8000-000000000002';
 customer constant uuid:='a0000000-0000-4000-8000-000000009039';
 inv constant uuid:='a0000000-0000-4000-8000-000000009040';
 rec constant uuid:='a0000000-0000-4000-8000-000000009041';
 rec2 constant uuid:='a0000000-0000-4000-8000-000000009042';
 maker constant uuid:='a0000000-0000-4000-8000-000000000011';
 reviewer constant uuid:='a0000000-0000-4000-8000-000000000012';
 j uuid; r uuid; r2 uuid;
begin
 if current_database()<>'onexa_gate_test' then raise exception 'G39_DISPOSABLE_ONLY'; end if;
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id',reviewer::text,true);
 insert into public.chart_of_accounts(tenant_id,code,category,account_type)
 values('tenant-smoke-A','G39-AR','assets','detail'),('tenant-smoke-A','G39-BANK','assets','detail');
 insert into public.onexa_account_role_mappings(tenant_id,legal_entity_id,account_role,account_code)
 values('tenant-smoke-A',e,'accounts_receivable','G39-AR'),('tenant-smoke-A',e,'cash_or_bank','G39-BANK')
 on conflict(tenant_id,legal_entity_id,account_role) do update set account_code=excluded.account_code,is_active=true;
 insert into public.onexa_business_documents(id,tenant_id,legal_entity_id,branch_id,document_type,module_key,status,currency,accounting_date,party_id,party_type,gross_total,subtotal,created_by)
 values(inv,'tenant-smoke-A',e,b,'sales_invoice','sales','posted','SAR','2026-11-10',customer,'customer',100,100,maker);
 j:=public.onexa_post_journal(e,'sales_invoice',inv::text,1,'approved','{}','2026-11-10','2026-11','SAR','synthetic invoice',
 '[{"account_code":"G39-AR","debit":100,"credit":0},{"account_code":"2100","debit":0,"credit":100}]');
 update public.onexa_business_documents set posted_journal_id=j where id=inv;
 insert into public.onexa_sales_posting_runs values(inv,'tenant-smoke-A',e,j,1,100);
 insert into public.onexa_business_documents(id,tenant_id,legal_entity_id,branch_id,document_type,module_key,status,currency,accounting_date,party_id,party_type,gross_total,subtotal,created_by,source_snapshot)
 select id,'tenant-smoke-A',e,b,'customer_receipt','sales','approved','SAR','2026-11-20',customer,'customer',100,100,maker,
 jsonb_build_object('invoice_allocations',jsonb_build_array(jsonb_build_object('invoice_id',inv,'amount',100)))
 from unnest(array[rec,rec2]) id;
 insert into public.onexa_business_document_lines(tenant_id,document_id,item_id,tax_amount,net_amount,gross_amount)
 select 'tenant-smoke-A',id,null,0,100,100 from unnest(array[rec,rec2]) id;
 r:=public.onexa_post_customer_receipt(rec,'2026-11');
 if not exists(select 1 from public.onexa_customer_receivables_reconciliation where invoice_id=inv and outstanding_amount=0 and reconciliation_status='reconciled') then
  raise exception 'G39_ACTIVE_RECEIPT_NOT_COUNTED'; end if;
 begin
  perform public.onexa_post_customer_receipt(rec2,'2026-11');
  raise exception 'G39_DUPLICATE_COLLECTION_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_RECEIPT_INVOICE_OVERPAYMENT' then raise; end if; end;
 perform public.onexa_reverse_journal(r,'2026-11-21','2026-11','synthetic receipt reversal');
 if not exists(select 1 from public.onexa_customer_receivables_reconciliation where invoice_id=inv and outstanding_amount=100 and collected_amount=0 and reconciliation_status='reconciled')
 or not exists(select 1 from public.onexa_customer_receipt_allocation_evidence where receipt_id=rec and evidence_status='reversed') then
  raise exception 'G39_REVERSED_RECEIPT_NOT_RESTORED'; end if;
 begin
  perform public.onexa_post_customer_receipt(rec,'2026-11');
  raise exception 'G39_REVERSED_RECEIPT_RETRY_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_RECEIPT_RETRY_EVIDENCE_INVALID' then raise; end if; end;
 r2:=public.onexa_post_customer_receipt(rec2,'2026-11');
 if r2=r or not exists(select 1 from public.onexa_customer_receivables_reconciliation where invoice_id=inv and outstanding_amount=0 and reconciliation_status='reconciled')
 or (select count(*) from public.onexa_customer_receipt_allocations where invoice_id=inv)<>2 then
  raise exception 'G39_RECOLLECTION_OR_HISTORY_INVALID'; end if;
 begin
  update public.onexa_customer_receipt_postings set amount=99 where document_id=rec2;
  if not exists(select 1 from public.onexa_customer_receivables_reconciliation where invoice_id=inv and reconciliation_status='allocation_evidence_invalid') then
   raise exception 'G39_CORRUPT_RECEIPT_ACCEPTED'; end if;
  raise exception 'G39_FIXTURE_ROLLBACK';
 exception when others then if sqlerrm<>'G39_FIXTURE_ROLLBACK' then raise; end if; end;
 begin
  update public.onexa_customer_receipt_allocations set amount=99 where receipt_id=rec2;
  if not exists(select 1 from public.onexa_customer_receivables_reconciliation where invoice_id=inv and reconciliation_status='allocation_evidence_invalid') then
    raise exception 'G39_ALLOCATION_SUM_CORRUPTION_ACCEPTED'; end if;
  raise exception 'G39_FIXTURE_ROLLBACK';
 exception when others then if sqlerrm<>'G39_FIXTURE_ROLLBACK' then raise; end if; end;
 perform set_config('test.tenant_id','tenant-smoke-B',true);
 perform set_config('test.user_id','b0000000-0000-4000-8000-000000000011',true);
 if exists(select 1 from public.onexa_customer_receivables_reconciliation where invoice_id=inv)
 or exists(select 1 from public.onexa_customer_receipt_allocation_evidence where invoice_id=inv) then
  raise exception 'G39_CROSS_TENANT_EVIDENCE_VISIBLE'; end if;
end;
$test$;
rollback;
