-- Disposable B4 integration only, no hosted data.
begin;
do $test$
declare
 e constant uuid := 'a0000000-0000-4000-8000-000000009021';
 j uuid;
 rev uuid;
 report jsonb;
 cash jsonb;
begin
 if current_database()<>'onexa_gate_test' or to_regclass('public.fixture_module_grants') is null then
  raise exception 'B4_TB_DISPOSABLE_ONLY';
 end if;
 insert into public.onexa_legal_entities(id,tenant_id,code,name_ar)
 values(e,'tenant-smoke-A','TBTEST','Synthetic TB');
 insert into public.onexa_fiscal_periods(tenant_id,legal_entity_id,period_code,starts_on,ends_on,status)
 values('tenant-smoke-A',e,'2026-11','2026-11-01','2026-11-30','open'),
       ('tenant-smoke-A',e,'2026-12','2026-12-01','2026-12-31','open');
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000011',true);
 -- The old G42 fixture uses a generic 'expenses' label; the actual
 -- report contract uses the canonical production COA categories.
 update public.chart_of_accounts set category='operating_expenses'
 where tenant_id='tenant-smoke-A' and code='5200';
 j:=public.onexa_post_journal(e,'sales_invoice','B4-TB-TEST',1,'approved','{}'::jsonb,
  '2026-11-18','2026-11','SAR','Synthetic TB',
  '[{"account_code":"5200","debit":93.25,"credit":0},{"account_code":"2100","debit":0,"credit":93.25}]'::jsonb);
 rev:=public.onexa_reverse_journal(j,'2026-12-01','2026-12','Synthetic reversal');
 report:=public.onexa_b4_trial_balance(e,'2026-11','SAR');
 select a into cash from jsonb_array_elements(report->'accounts') a where a->>'account_code'='5200';
 if cash->>'category' is distinct from 'operating_expenses'
    or (report->>'journal_count')::int<>1 or (cash->>'opening')::numeric<>0
    or (cash->>'movement_debit')::numeric<>93.25 or (cash->>'closing')::numeric<>93.25 then
   raise exception 'B4_TB_REVERSED_ORIGINAL_HISTORY_LOST';
 end if;
 report:=public.onexa_b4_trial_balance(e,'2026-12','SAR');
 select a into cash from jsonb_array_elements(report->'accounts') a where a->>'account_code'='5200';
 if (report->>'journal_count')::int<>2 or (cash->>'opening')::numeric<>93.25
    or (cash->>'movement_credit')::numeric<>93.25 or (cash->>'closing')::numeric<>0
    or (report->>'closing_net')::numeric<>0 then
   raise exception 'B4_TB_REVERSAL_PERIOD_INCORRECT';
 end if;
 if (public.onexa_b4_trial_balance(e,'2026-12','USD')->>'journal_count')::int<>0 then
   raise exception 'B4_TB_CURRENCY_MIXED';
 end if;
 begin
  update public.onexa_journal_lines set debit=94.25 where journal_id=j and line_number=1;
  perform public.onexa_b4_trial_balance(e,'2026-12','SAR');
  raise exception 'B4_TB_CORRUPT_LEDGER_ACCEPTED';
 exception when others then
  if sqlerrm<>'ONEXA_B4_TB_LEDGER_INTEGRITY_FAILED' then raise; end if;
 end;
 begin
  update public.chart_of_accounts set category='expenses'
  where tenant_id='tenant-smoke-A' and code='5200';
  perform public.onexa_b4_trial_balance(e,'2026-12','SAR');
  raise exception 'B4_TB_UNCLASSIFIED_ACCOUNT_ACCEPTED';
 exception when others then
  if sqlerrm<>'ONEXA_B4_TB_LEDGER_INTEGRITY_FAILED' then raise; end if;
 end;
 perform set_config('test.tenant_id','tenant-smoke-B',true);
 perform set_config('test.user_id','b0000000-0000-4000-8000-000000000011',true);
 begin
  perform public.onexa_b4_trial_balance(e,'2026-12','SAR');
  raise exception 'B4_TB_CROSS_TENANT_ALLOWED';
 exception when others then
  if sqlerrm<>'ONEXA_B4_TB_PERIOD_NOT_FOUND' then raise; end if;
 end;
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000011',true);
 delete from public.fixture_module_grants where tenant_id='tenant-smoke-A'
  and user_id=auth.uid() and module_key='finance' and action='read';
 begin
  perform public.onexa_b4_trial_balance(e,'2026-12','SAR');
  raise exception 'B4_TB_NO_READ_PERMISSION_ALLOWED';
 exception when others then
  if sqlerrm<>'ONEXA_B4_TB_FORBIDDEN' then raise; end if;
 end;
 if has_function_privilege('anon','public.onexa_b4_trial_balance(uuid,text,text)','EXECUTE') then
  raise exception 'B4_TB_ANON_ALLOWED';
 end if;
end;
$test$;
rollback;
