-- Disposable PostgreSQL only. Exercise real captured B4 publisher and
-- report functions; all synthetic data and metadata changes roll back.
begin;
do $test$
declare
 e constant uuid := 'a0000000-0000-4000-8000-000000009025';
 d constant uuid := 'a0000000-0000-4000-8000-000000009026';
 j uuid;
 j2 uuid;
 result jsonb;
begin
 if current_database()<>'onexa_gate_test' or to_regclass('public.fixture_module_grants') is null then
  raise exception 'B4_CLOSE_DISPOSABLE_ONLY';
 end if;
 insert into public.onexa_legal_entities(id,tenant_id,code,name_ar)
 values(e,'tenant-smoke-A','CLOSETEST','Synthetic close');
 insert into public.onexa_fiscal_periods(tenant_id,legal_entity_id,period_code,starts_on,ends_on,status)
 values('tenant-smoke-A',e,'2026-11','2026-11-01','2026-11-30','open'),
       ('tenant-smoke-A',e,'2026-12','2026-12-01','2026-12-31','open');
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000011',true);
 update public.chart_of_accounts set category='operating_expenses'
 where tenant_id='tenant-smoke-A' and code='5200';
 result:=public.onexa_b4_close_precheck(e,'2026-12');
 if result->>'observed_checks_clear' is distinct from 'false'
    or result->>'close_authorized' is distinct from 'false'
    or (result->>'currency_count')::int<>0 then raise exception 'B4_CLOSE_EMPTY_LEDGER_CERTIFIED'; end if;

 insert into public.onexa_business_documents(id,tenant_id,legal_entity_id,document_type,module_key,status,currency,accounting_date)
 values(d,'tenant-smoke-A',e,'sales_invoice','finance','approved','SAR','2026-11-18');
 j:=public.onexa_post_journal(e,'sales_invoice',d::text,1,'approved','{}'::jsonb,
 '2026-11-18','2026-11','SAR','Synthetic sale',
 '[{"account_code":"5200","debit":93.25,"credit":0},{"account_code":"2100","debit":0,"credit":93.25}]'::jsonb);
 j2:=public.onexa_post_journal(e,'sales_invoice','CLOSE-USD-SYNTHETIC',1,'approved','{}'::jsonb,
 '2026-12-01','2026-12','USD','Synthetic foreign currency',
 '[{"account_code":"5200","debit":12.50,"credit":0},{"account_code":"2100","debit":0,"credit":12.50}]'::jsonb);
 result:=public.onexa_b4_close_precheck(e,'2026-12');
 if (result->>'currency_count')::int<>2 or (result->>'verified_journal_count')::int<>2
    or (result->>'pending_business_documents')::int<>1
    or (result->>'prior_unclosed_periods')::int<>1
    or result->>'observed_checks_clear' is distinct from 'false' then
  raise exception 'B4_CLOSE_BACKLOG_OR_CURRENCY_LOST';
 end if;
 update public.onexa_business_documents set status='posted',posted_journal_id=j2 where id=d;
 result:=public.onexa_b4_close_precheck(e,'2026-12');
 if (result->>'missing_or_wrong_receipts')::int<>1 then raise exception 'B4_CLOSE_WRONG_RECEIPT_NOT_DETECTED'; end if;
 update public.onexa_business_documents set posted_journal_id=j where id=d;
 update public.onexa_fiscal_periods set status='closed' where legal_entity_id=e and period_code='2026-11';
 result:=public.onexa_b4_close_precheck(e,'2026-12');
 if result->>'observed_checks_clear' is distinct from 'true'
    or result->>'manual_review_required' is distinct from 'true'
    or result->>'close_authorized' is distinct from 'false'
    or result->>'period_status' is distinct from 'open' then raise exception 'B4_CLOSE_FALSE_CERTIFICATION'; end if;
 begin
  update public.onexa_journal_lines set debit=13.50 where journal_id=j2 and line_number=1;
  result:=public.onexa_b4_close_precheck(e,'2026-12');
  if (result->>'invalid_currency_count')::int<>1
      or result->>'observed_checks_clear' is distinct from 'false' then raise exception 'B4_CLOSE_CORRUPT_CURRENCY_IGNORED'; end if;
  raise exception 'B4_CLOSE_FIXTURE_ROLLBACK';
 exception when others then
  if sqlerrm<>'B4_CLOSE_FIXTURE_ROLLBACK' then raise; end if;
 end;
 if not exists(select 1 from public.onexa_fiscal_periods where legal_entity_id=e and period_code='2026-12' and status='open') then
   raise exception 'B4_CLOSE_DIAGNOSTIC_MUTATED_PERIOD';
 end if;
 perform set_config('test.tenant_id','tenant-smoke-B',true);
 perform set_config('test.user_id','b0000000-0000-4000-8000-000000000011',true);
 begin
  perform public.onexa_b4_close_precheck(e,'2026-12');
  raise exception 'B4_CLOSE_CROSS_TENANT_ALLOWED';
 exception when others then
  if sqlerrm not in ('ONEXA_B4_CLOSE_PRECHECK_PERIOD_NOT_FOUND','ONEXA_B4_CLOSE_PRECHECK_FORBIDDEN') then raise; end if;
 end;
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000011',true);
 delete from public.fixture_module_grants where tenant_id='tenant-smoke-A' and user_id=auth.uid() and module_key='finance' and action='read';
 begin
  perform public.onexa_b4_close_precheck(e,'2026-12');
  raise exception 'B4_CLOSE_UNAUTHORIZED_ALLOWED';
 exception when others then
  if sqlerrm<>'ONEXA_B4_CLOSE_PRECHECK_FORBIDDEN' then raise; end if;
 end;
 if has_function_privilege('anon','public.onexa_b4_close_precheck(uuid,text)','EXECUTE') then
  raise exception 'B4_CLOSE_ANON_ALLOWED';
 end if;
end;
$test$;
rollback;
