-- Synthetic only. All test writes rollback.
begin;
do $test$
declare
  _good jsonb := '[{"account_code":"5200","debit":"100.10","credit":"0"},{"account_code":"2100","debit":"0","credit":"100.10"}]';
  _new jsonb := '[{"account_code":"5200","debit":"200","credit":"0"},{"account_code":"2100","debit":"0","credit":"200"}]';
  _original uuid[];
  _bad jsonb;
begin
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000011',true);
 insert into public.trial_balance_entries(tenant_id,period,account_code,account_name,debit,credit)
 values('tenant-smoke-B','2026-11','B-only','Foreign fixture',99,99);
 if public.onexa_replace_imported_trial_balance('2026-11',_good)<>2 then
   raise exception 'TB_INITIAL_IMPORT_FAILED';
 end if;
 select array_agg(id order by id) into _original from public.trial_balance_entries where tenant_id='tenant-smoke-A';
 foreach _bad in array array[
   '[]'::jsonb,
   '[{"account_code":"5200","debit":"1.001","credit":"1.001"}]'::jsonb,
   '[{"account_code":"5200","debit":"1","credit":"0"}]'::jsonb,
   '[{"account_code":"9999","debit":"1","credit":"1"}]'::jsonb,
   '[{"account_code":"5200","debit":"1","credit":"1"},{"account_code":"5200","debit":"1","credit":"1"}]'::jsonb
 ] loop
   begin
     perform public.onexa_replace_imported_trial_balance('2026-11',_bad);
     raise exception 'TB_INVALID_IMPORT_ACCEPTED';
   exception when others then
     if sqlerrm not in ('ONEXA_TB_IMPORT_ROWS_INVALID','ONEXA_TB_IMPORT_LINE_INVALID',
       'ONEXA_TB_IMPORT_NOT_BALANCED','ONEXA_TB_IMPORT_ACCOUNT_INVALID','ONEXA_TB_IMPORT_DUPLICATE_ACCOUNT') then raise; end if;
   end;
 end loop;
 if (select array_agg(id order by id) from public.trial_balance_entries where tenant_id='tenant-smoke-A') is distinct from _original then
   raise exception 'TB_INVALID_IMPORT_LOST_ORIGINAL';
 end if;
 -- Inject an insert constraint failure AFTER deletion, proving rollback.
 begin
   alter table public.trial_balance_entries add constraint fixture_deny_large_import check (debit<=150);
   perform public.onexa_replace_imported_trial_balance('2026-11',_new);
   raise exception 'TB_INSERT_FAILURE_NOT_EXERCISED';
 exception when check_violation then null;
 end;
 if (select array_agg(id order by id) from public.trial_balance_entries where tenant_id='tenant-smoke-A') is distinct from _original then
   raise exception 'TB_INSERT_FAILURE_LOST_ORIGINAL';
 end if;
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000012',true);
 begin
   perform public.onexa_replace_imported_trial_balance('2026-11',_new);
   raise exception 'TB_UNAUTHORIZED_IMPORT_ACCEPTED';
 exception when others then
   if sqlerrm <> 'ONEXA_TB_IMPORT_FORBIDDEN' then raise; end if;
 end;
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000011',true);
 -- Execute the volatile replacement in a separate PL/pgSQL statement;
 -- SQL boolean evaluation order and statement snapshots must not determine
 -- whether a subsequent read observes its writes.
 if public.onexa_replace_imported_trial_balance('2026-11',_new)<>2 then
   raise exception 'TB_REPLACEMENT_COUNT_INVALID';
 end if;
 if (select sum(debit) from public.trial_balance_entries where tenant_id='tenant-smoke-A') is distinct from 200::numeric then
   raise exception 'TB_REPLACEMENT_AMOUNT_INVALID';
 end if;
 if (select count(*) from public.trial_balance_entries where tenant_id='tenant-smoke-B' and debit=99)<>1 then
   raise exception 'TB_REPLACEMENT_FOREIGN_TENANT_CHANGED';
 end if;
 if has_table_privilege('authenticated','public.trial_balance_entries','DELETE')
   or has_function_privilege('anon','public.onexa_replace_imported_trial_balance(text,jsonb)','EXECUTE') then
   raise exception 'TB_REPLACEMENT_ACL_INVALID';
 end if;
end;
$test$;
rollback;
