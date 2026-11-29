-- Actual Gate41 with strict B4, disposable synthetic ledger only.
begin;
do $test$
declare
 e constant uuid:='a0000000-0000-4000-8000-000000000001';
 b constant uuid:='a0000000-0000-4000-8000-000000000002';
 a1 constant uuid:='a0000000-0000-4000-8000-000000009051';
 a2 constant uuid:='a0000000-0000-4000-8000-000000009052';
 d constant uuid:='a0000000-0000-4000-8000-000000009053';
 maker constant uuid:='a0000000-0000-4000-8000-000000000011';
 reviewer constant uuid:='a0000000-0000-4000-8000-000000000012';
 j uuid;
begin
 if current_database()<>'onexa_gate_test' then raise exception 'G41_DISPOSABLE_ONLY'; end if;
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id',reviewer::text,true);
 insert into public.chart_of_accounts(tenant_id,code,category,account_type)
 values('tenant-smoke-A','G41-SOURCE','assets','detail'),('tenant-smoke-A','G41-DEST','assets','detail');
 insert into public.onexa_treasury_accounts(id,tenant_id,legal_entity_id,branch_id,account_code,display_name)
 values(a1,'tenant-smoke-A',e,b,'G41-SOURCE','Synthetic source'),(a2,'tenant-smoke-A',e,b,'G41-DEST','Synthetic destination');
 insert into public.onexa_business_documents(id,tenant_id,legal_entity_id,branch_id,document_type,module_key,status,currency,accounting_date,gross_total,subtotal,created_by,source_snapshot)
 values(d,'tenant-smoke-A',e,b,'bank_transfer','finance','approved','SAR','2026-11-18',100.25,100.25,maker,
 jsonb_build_object('source_account_id',a1,'destination_account_id',a2));
 insert into public.onexa_business_document_lines(tenant_id,document_id,item_id,tax_amount,net_amount,gross_amount)
 values('tenant-smoke-A',d,null,0,100.25,100.25);
 j:=public.onexa_post_bank_transfer(d,'2026-11');
 if not exists(select 1 from public.onexa_bank_transfer_reconciliation where document_id=d and reconciliation_status='reconciled')
   or public.onexa_post_bank_transfer(d,'2026-11') is distinct from j then
   raise exception 'G41_VALID_RECEIPT_FAILED';
 end if;
 begin
   perform public.onexa_post_bank_transfer(d,'2026-12');
   raise exception 'G41_CHANGED_PERIOD_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_BANK_TRANSFER_RECEIPT_INVALID' then raise; end if; end;
 begin
   update public.onexa_journal_lines set account_code='G41-SOURCE' where journal_id=j and line_number=1;
   if not exists(select 1 from public.onexa_bank_transfer_reconciliation where document_id=d and reconciliation_status='journal_line_mismatch') then
     raise exception 'G41_BALANCED_WRONG_ACCOUNT_ACCEPTED'; end if;
   begin
     perform public.onexa_post_bank_transfer(d,'2026-11');
     raise exception 'G41_CORRUPT_RETRY_ACCEPTED';
   exception when others then if sqlerrm<>'ONEXA_BANK_TRANSFER_RECEIPT_INVALID' then raise; end if; end;
   raise exception 'G41_FIXTURE_ROLLBACK';
 exception when others then if sqlerrm<>'G41_FIXTURE_ROLLBACK' then raise; end if; end;
 begin
   update public.onexa_journal_lines set dimensions=dimensions||jsonb_build_object('bankAccount',a1) where journal_id=j and line_number=1;
   if not exists(select 1 from public.onexa_bank_transfer_reconciliation where document_id=d and reconciliation_status='journal_line_mismatch') then
     raise exception 'G41_WRONG_BANK_DIMENSION_ACCEPTED'; end if;
   raise exception 'G41_FIXTURE_ROLLBACK';
 exception when others then if sqlerrm<>'G41_FIXTURE_ROLLBACK' then raise; end if; end;
 begin
   delete from public.onexa_posting_registry where journal_id=j;
   if not exists(select 1 from public.onexa_bank_transfer_reconciliation where document_id=d and reconciliation_status='registry_mismatch') then
     raise exception 'G41_MISSING_REGISTRY_ACCEPTED'; end if;
   raise exception 'G41_FIXTURE_ROLLBACK';
 exception when others then if sqlerrm<>'G41_FIXTURE_ROLLBACK' then raise; end if; end;
 perform public.onexa_reverse_journal(j,'2026-11-19','2026-11','synthetic bank reversal');
 if not exists(select 1 from public.onexa_bank_transfer_reconciliation where document_id=d and reconciliation_status='journal_reversed_or_missing') then
   raise exception 'G41_REVERSED_TRANSFER_RECONCILED'; end if;
 perform set_config('test.tenant_id','tenant-smoke-B',true);
 perform set_config('test.user_id','b0000000-0000-4000-8000-000000000011',true);
 if exists(select 1 from public.onexa_bank_transfer_reconciliation where document_id=d) then raise exception 'G41_FOREIGN_TRANSFER_VISIBLE'; end if;
end;
$test$;
rollback;
