-- Actual B4/G38, disposable synthetic fixture. Roll back every test write.
begin;
do $test$
declare
 e constant uuid:='a0000000-0000-4000-8000-000000000001';
 b constant uuid:='a0000000-0000-4000-8000-000000000002';
 a constant uuid:='a0000000-0000-4000-8000-000000009061';
 maker constant uuid:='a0000000-0000-4000-8000-000000000011';
 reviewer constant uuid:='a0000000-0000-4000-8000-000000000012';
 j uuid;
begin
 if current_database()<>'onexa_gate_test' then raise exception 'G38_DISPOSABLE_ONLY'; end if;
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id',reviewer::text,true);
 insert into public.chart_of_accounts(tenant_id,code,category,account_type)
 values('tenant-smoke-A','G38-EXP','operating_expenses','detail'),('tenant-smoke-A','G38-ACC','assets','detail');
 insert into public.onexa_account_role_mappings(tenant_id,legal_entity_id,account_role,account_code)
 values('tenant-smoke-A',e,'depreciation_expense','G38-EXP'),('tenant-smoke-A',e,'accumulated_depreciation','G38-ACC')
 on conflict(tenant_id,legal_entity_id,account_role) do update set account_code=excluded.account_code,is_active=true;
 insert into public.fixed_assets(id,tenant_id,asset_code,asset_name,cost,salvage_value,accumulated_depreciation,
 opening_accumulated_depreciation,net_book_value,useful_life_years,legal_entity_id,branch_id,depreciation_start_date,status,imported_by)
 values(a,'tenant-smoke-A','G38-SYNTH','Synthetic asset',1200,0,0,0,1200,1,e,b,'2026-11-01','active',maker);
 j:=public.onexa_post_asset_depreciation(a,'2026-11','2026-11-30');
 if not exists(select 1 from public.fixed_assets where id=a and accumulated_depreciation=100 and net_book_value=1100)
 or not exists(select 1 from public.onexa_asset_depreciation_receipt_evidence where asset_id=a and evidence_status='verified')
 or public.onexa_post_asset_depreciation(a,'2026-11','2026-11-30') is distinct from j then
  raise exception 'G38_VALID_RECEIPT_OR_REGISTER_FAILED'; end if;
 begin
  perform public.onexa_post_asset_depreciation(a,'2026-11','2026-11-29');
  raise exception 'G38_CHANGED_DATE_RETRY_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_ASSET_DEPRECIATION_RECEIPT_INVALID' then raise; end if; end;
 begin
  update public.onexa_journal_lines set account_code='G38-ACC' where journal_id=j and line_number=1;
  if not exists(select 1 from public.onexa_asset_accounting_reconciliation where asset_id=a and reconciliation_status='ledger_receipt_unverified') then
    raise exception 'G38_WRONG_ACCOUNT_NOT_DETECTED'; end if;
  begin
   perform public.onexa_post_asset_depreciation(a,'2026-12','2026-12-31');
   raise exception 'G38_CORRUPT_HISTORY_ACCEPTED';
  exception when others then if sqlerrm<>'ONEXA_ASSET_DEPRECIATION_HISTORY_UNVERIFIED' then raise; end if; end;
  raise exception 'G38_FIXTURE_ROLLBACK';
 exception when others then if sqlerrm<>'G38_FIXTURE_ROLLBACK' then raise; end if; end;
 begin
  update public.onexa_journal_headers set source_snapshot=source_snapshot-'expense_account_code' where id=j;
  if not exists(select 1 from public.onexa_asset_depreciation_receipt_evidence where asset_id=a and evidence_status='historical_mapping_unverified') then
    raise exception 'G38_HISTORICAL_MAPPING_GUESSED'; end if;
  raise exception 'G38_FIXTURE_ROLLBACK';
 exception when others then if sqlerrm<>'G38_FIXTURE_ROLLBACK' then raise; end if; end;
 perform public.onexa_reverse_journal(j,'2026-12-01','2026-12','synthetic depreciation reversal');
 if not exists(select 1 from public.onexa_asset_depreciation_receipt_evidence where asset_id=a and evidence_status='journal_reversed') then
    raise exception 'G38_REVERSAL_IGNORED'; end if;
 begin
  perform public.onexa_post_asset_depreciation(a,'2026-12','2026-12-31');
  raise exception 'G38_REVERSED_HISTORY_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_ASSET_DEPRECIATION_HISTORY_UNVERIFIED' then raise; end if; end;
 perform set_config('test.tenant_id','tenant-smoke-B',true);
 perform set_config('test.user_id','b0000000-0000-4000-8000-000000000011',true);
 if exists(select 1 from public.onexa_asset_accounting_reconciliation where asset_id=a)
 or exists(select 1 from public.onexa_asset_depreciation_receipt_evidence where asset_id=a) then
    raise exception 'G38_FOREIGN_ASSET_VISIBLE'; end if;
end;
$test$;
rollback;
