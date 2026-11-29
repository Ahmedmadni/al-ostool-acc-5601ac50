-- Actual source-controlled Gate37 function running against ACTUAL captured B4
-- engine + strict B4 candidate, with fake (not verified) HR Gate7/8 parents.
-- Synthetic financial data ONLY. All posting, tampering and tests ROLLBACK.
begin;
do $gate37$
declare
  e constant uuid := 'a0000000-0000-4000-8000-000000000001';
  b constant uuid := 'a0000000-0000-4000-8000-000000000002';
  run_id constant uuid := 'a0000000-0000-4000-8000-000000009037';
  l_id constant uuid := 'a0000000-0000-4000-8000-000000009040';
  cost_id constant uuid := 'a0000000-0000-4000-8000-000000009041';
  employee_id constant uuid := 'a0000000-0000-4000-8000-000000009038';
  project_id constant uuid := 'a0000000-0000-4000-8000-000000009039';
  ledger uuid;
  replay uuid;
  before_journals bigint;
begin
  if current_database() <> 'onexa_gate_test'
    or to_regclass('public.fixture_module_grants') is null
    or to_regclass('public.onexa_payroll_posting_runs') is null then
    raise exception 'G37_REAL_B4_E2E_DISPOSABLE_ONLY';
  end if;
  perform set_config('test.tenant_id','tenant-smoke-A',true);
  perform set_config('test.user_id','a0000000-0000-4000-8000-000000000011',true);

  -- Cross-tenant payroll run must be invisible even to a B-tenant poster.
  perform set_config('test.tenant_id','tenant-smoke-B',true);
  perform set_config('test.user_id','b0000000-0000-4000-8000-000000000011',true);
  begin
    perform public.onexa_post_payroll_run(
      run_id,'b0000000-0000-4000-8000-000000000001',
      'b0000000-0000-4000-8000-000000000002','2026-11');
    raise exception 'G37_CROSS_TENANT_PAYROLL_RUN_ACCEPTED';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_RUN_NOT_FOUND' then raise; end if;
  end;
  perform set_config('test.tenant_id','tenant-smoke-A',true);
  perform set_config('test.user_id','a0000000-0000-4000-8000-000000000011',true);

  -- Tenant-isolated source, employee, project and cost-ledger checks.
  begin
    update public.hr_payroll_lines set tenant_id='tenant-smoke-B' where id=l_id;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_FOREIGN_TENANT_SOURCE_ACCEPTED';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_SOURCE_TENANT_MISMATCH' then raise; end if;
  end;

  begin
    update public.hr_employees set tenant_id='tenant-smoke-B' where id=employee_id;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_FOREIGN_TENANT_EMPLOYEE_ACCEPTED';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_EMPLOYEE_TENANT_MISMATCH' then raise; end if;
  end;

  begin
    update public.projects set tenant_id='tenant-smoke-B' where id=project_id;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_FOREIGN_TENANT_PROJECT_ACCEPTED';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_PROJECT_TENANT_MISMATCH' then raise; end if;
  end;

  begin
    update public.cost_entries set tenant_id='tenant-smoke-B' where id=cost_id;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_FOREIGN_TENANT_COST_ACCEPTED';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_COST_SYNC_REQUIRED' then raise; end if;
  end;

  begin
    -- Cost linked to the correct payroll line but a DIFFERENT project must
    -- not be counted as a valid project cost receipt.
    update public.cost_entries set project_id=null where id=cost_id;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_WRONG_PROJECT_COST_RECEIPT_ACCEPTED';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_COST_SYNC_REQUIRED' then raise; end if;
  end;

  begin
    -- Two payroll lines with correctly balanced aggregate amounts can hide
    -- equal/opposite cost-entry errors. Neither source may pass individually.
    update public.hr_payroll_lines
      set gross_salary=500,net_salary=500 where id=l_id;
    update public.cost_entries set amount=500.01 where id=cost_id;
    insert into public.hr_employees(id,tenant_id,department_id)
    values ('a0000000-0000-4000-8000-000000009042','tenant-smoke-A',null);
    insert into public.cost_entries(id,tenant_id,project_id,meta,amount)
    values (
      'a0000000-0000-4000-8000-000000009044','tenant-smoke-A',
      project_id,
      '{"source":"hr_payroll","payroll_line_id":"a0000000-0000-4000-8000-000000009043"}'::jsonb,
      499.99
    );
    insert into public.hr_payroll_lines(
      id,run_id,tenant_id,employee_id,project_id,cost_entry_id,
      gross_salary,overtime,unpaid_leave_deduction,sick_leave_deduction,
      absence_deduction,late_deduction,gosi_employer,
      net_salary,gosi_employee,loan_deduction
    ) values (
      'a0000000-0000-4000-8000-000000009043',
      run_id,'tenant-smoke-A',
      'a0000000-0000-4000-8000-000000009042',
      project_id,'a0000000-0000-4000-8000-000000009044',
      500,0,0,0,0,0,0,500,0,0
    );
    if (select reconciliation_status from public.onexa_payroll_accounting_reconciliation
        where payroll_run_id=run_id) is distinct from 'cost_value_mismatch' then
      raise exception 'G37_VIEW_ACCEPTED_OFFSETTING_COST_ERRORS';
    end if;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_OFFSETTING_COST_LINE_ERRORS_ACCEPTED';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_COST_LINE_MISMATCH' then raise; end if;
  end;

  begin
    update public.cost_entries set amount=1000.01 where id=cost_id;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_ONE_HALALA_COST_DRIFT_ACCEPTED';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_COST_LEDGER_MISMATCH' then raise; end if;
  end;
  begin
    update public.hr_payroll_lines set net_salary=999.99 where id=l_id;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_ONE_HALALA_ACCOUNTING_DRIFT_ACCEPTED';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_ACCOUNTING_EQUATION_MISMATCH' then raise; end if;
  end;

  begin
    -- A missing positive cost receipt masked by a linked zero-cost line.
    update public.hr_payroll_lines set cost_entry_id=null where id=l_id;
    update public.cost_entries
      set amount=0, meta=jsonb_build_object('source','hr_payroll',
        'payroll_line_id','a0000000-0000-4000-8000-000000009045')
      where id=cost_id;
    insert into public.hr_payroll_lines(
      id,run_id,tenant_id,employee_id,project_id,cost_entry_id,
      gross_salary,overtime,unpaid_leave_deduction,sick_leave_deduction,
      absence_deduction,late_deduction,gosi_employer,
      net_salary,gosi_employee,loan_deduction
    ) values (
      'a0000000-0000-4000-8000-000000009045',run_id,'tenant-smoke-A',
      employee_id,project_id,cost_id,0,0,0,0,0,0,0,0,0,0
    );
    if (select reconciliation_status from public.onexa_payroll_accounting_reconciliation
        where payroll_run_id=run_id) is distinct from 'cost_sync_pending' then
      raise exception 'G37_VIEW_ACCEPTED_MASKED_MISSING_COST';
    end if;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_MASKED_MISSING_COST_ACCEPTED';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_COST_SYNC_REQUIRED' then raise; end if;
  end;

  select count(*) into before_journals from public.onexa_journal_headers;
  -- The payroll operational status is PAID, but its accounting source status
  -- must be normalized to APPROVED for real shared B4 (no fake B4 publisher).
  ledger:=public.onexa_post_payroll_run(run_id,e,b,'2026-11');
  if ledger is null or not exists (
    select 1 from public.onexa_journal_headers h
    where h.id=ledger and h.tenant_id='tenant-smoke-A'
      and h.source_document_type='payroll_run'
      and h.source_document_id=run_id::text
      and h.state='posted' and h.total_debit=1000 and h.total_credit=1000
      and h.source_snapshot->>'posting_contract_version'='payroll-v1'
  ) then raise exception 'G37_PAID_RUN_CANONICAL_B4_JOURNAL_NOT_POSTED'; end if;

  if (select reconciliation_status
      from public.onexa_payroll_accounting_reconciliation
      where payroll_run_id=run_id) is distinct from 'reconciled' then
    raise exception 'G37_POSTED_JOURNAL_NOT_ACTUALLY_RECONCILED';
  end if;

  -- A historical posting row alone must not count as reconciled.
  -- Each deliberate corruption is reverted by its exception subtransaction.
  begin
    update public.onexa_journal_headers set source_snapshot='{}'::jsonb
    where id=ledger;
    if (select reconciliation_status
        from public.onexa_payroll_accounting_reconciliation
        where payroll_run_id=run_id) is distinct from 'journal_receipt_mismatch' then
      raise exception 'G37_VIEW_ACCEPTED_TAMPERED_SOURCE_SNAPSHOT';
    end if;
    raise exception 'G37_TEST_ROLLBACK_MARKER';
  exception when others then
    if sqlerrm <> 'G37_TEST_ROLLBACK_MARKER' then raise; end if;
  end;
  begin
    update public.onexa_journal_lines set debit=debit+1
    where journal_id=ledger and line_number=1;
    if (select reconciliation_status
        from public.onexa_payroll_accounting_reconciliation
        where payroll_run_id=run_id) is distinct from 'journal_receipt_mismatch' then
      raise exception 'G37_VIEW_ACCEPTED_TAMPERED_DEBIT_TOTAL';
    end if;
    raise exception 'G37_TEST_ROLLBACK_MARKER';
  exception when others then
    if sqlerrm <> 'G37_TEST_ROLLBACK_MARKER' then raise; end if;
  end;
  begin
    update public.onexa_journal_headers set state='reversed'
    where id=ledger;
    if (select reconciliation_status
        from public.onexa_payroll_accounting_reconciliation
        where payroll_run_id=run_id) is distinct from 'journal_reversed' then
      raise exception 'G37_VIEW_ACCEPTED_REVERSED_GL_AS_RECONCILED';
    end if;
    raise exception 'G37_TEST_ROLLBACK_MARKER';
  exception when others then
    if sqlerrm <> 'G37_TEST_ROLLBACK_MARKER' then raise; end if;
  end;
  begin
    delete from public.onexa_journal_lines where journal_id=ledger;
    if (select reconciliation_status
        from public.onexa_payroll_accounting_reconciliation
        where payroll_run_id=run_id) is distinct from 'journal_receipt_mismatch' then
      raise exception 'G37_VIEW_ACCEPTED_MISSING_GL_LINES';
    end if;
    raise exception 'G37_TEST_ROLLBACK_MARKER';
  exception when others then
    if sqlerrm <> 'G37_TEST_ROLLBACK_MARKER' then raise; end if;
  end;

  -- Preserve exact debit/credit totals while corrupting the actual GL receipt.
  begin
    update public.onexa_journal_lines set account_code='9999'
    where journal_id=ledger and line_number=1;
    if (select reconciliation_status from public.onexa_payroll_accounting_reconciliation
        where payroll_run_id=run_id) is distinct from 'journal_receipt_mismatch' then
      raise exception 'G37_VIEW_ACCEPTED_WRONG_GL_ACCOUNT';
    end if;
    raise exception 'G37_TEST_ROLLBACK_MARKER';
  exception when others then
    if sqlerrm <> 'G37_TEST_ROLLBACK_MARKER' then raise; end if;
  end;
  begin
    update public.onexa_journal_lines set dimensions=dimensions-'project'
    where journal_id=ledger and line_number=1;
    if (select reconciliation_status from public.onexa_payroll_accounting_reconciliation
        where payroll_run_id=run_id) is distinct from 'journal_receipt_mismatch' then
      raise exception 'G37_VIEW_ACCEPTED_WRONG_GL_DIMENSION';
    end if;
    raise exception 'G37_TEST_ROLLBACK_MARKER';
  exception when others then
    if sqlerrm <> 'G37_TEST_ROLLBACK_MARKER' then raise; end if;
  end;
  begin
    update public.onexa_account_role_mappings set is_active=false
    where tenant_id='tenant-smoke-A' and legal_entity_id=e
      and account_role='payroll_expense_or_project_cost';
    if (select reconciliation_status from public.onexa_payroll_accounting_reconciliation
        where payroll_run_id=run_id) is distinct from 'journal_receipt_mismatch' then
      raise exception 'G37_VIEW_ACCEPTED_MISSING_ACCOUNT_MAPPING';
    end if;
    raise exception 'G37_TEST_ROLLBACK_MARKER';
  exception when others then
    if sqlerrm <> 'G37_TEST_ROLLBACK_MARKER' then raise; end if;
  end;
  if (select reconciliation_status from public.onexa_payroll_accounting_reconciliation
      where payroll_run_id=run_id) is distinct from 'reconciled' then
    raise exception 'G37_VIEW_NOT_RECONCILED_AFTER_ROLLBACK';
  end if;

  begin
    update public.onexa_posting_registry set source_revision=2 where journal_id=ledger;
    if (select reconciliation_status from public.onexa_payroll_accounting_reconciliation
        where payroll_run_id=run_id) is distinct from 'journal_receipt_mismatch' then
      raise exception 'G37_VIEW_ACCEPTED_WRONG_REGISTRY_REVISION';
    end if;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_REPLAY_ACCEPTED_WRONG_REGISTRY_REVISION';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_POSTING_RETRY_CONFLICT' then raise; end if;
  end;
  begin
    delete from public.onexa_posting_registry where journal_id=ledger;
    if (select reconciliation_status from public.onexa_payroll_accounting_reconciliation
        where payroll_run_id=run_id) is distinct from 'journal_receipt_mismatch' then
      raise exception 'G37_VIEW_ACCEPTED_MISSING_REGISTRY';
    end if;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_REPLAY_ACCEPTED_MISSING_REGISTRY';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_POSTING_RETRY_CONFLICT' then raise; end if;
  end;
  begin
    update public.onexa_posting_registry set idempotency_key=idempotency_key || ':wrong'
    where journal_id=ledger;
    if (select reconciliation_status from public.onexa_payroll_accounting_reconciliation
        where payroll_run_id=run_id) is distinct from 'journal_receipt_mismatch' then
      raise exception 'G37_VIEW_ACCEPTED_WRONG_REGISTRY_KEY';
    end if;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_REPLAY_ACCEPTED_WRONG_REGISTRY_KEY';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_POSTING_RETRY_CONFLICT' then raise; end if;
  end;

  replay:=public.onexa_post_payroll_run(run_id,e,b,'2026-11');
  if replay is distinct from ledger then
    raise exception 'G37_IDENTICAL_REPLAY_NOT_IDEMPOTENT';
  end if;

  begin
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-12');
    raise exception 'G37_CONFLICTING_PERIOD_REPLAY_ACCEPTED';
  exception when others then
    if sqlerrm<>'ONEXA_PAYROLL_POSTING_RETRY_CONFLICT' then raise; end if;
  end;

  begin
    update public.onexa_journal_lines set account_code='9999'
    where journal_id=ledger and line_number=1;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_MUTATED_ORIGINAL_GL_LINE_ACCEPTED';
  exception when others then
    if sqlerrm<>'ONEXA_PAYROLL_POSTING_RETRY_CONFLICT' then raise; end if;
  end;

  begin
    update public.onexa_journal_headers set source_snapshot='{}'::jsonb
    where id=ledger;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_MUTATED_SOURCE_SNAPSHOT_ACCEPTED';
  exception when others then
    if sqlerrm<>'ONEXA_PAYROLL_POSTING_RETRY_CONFLICT' then raise; end if;
  end;

  begin
    update public.onexa_journal_headers set state='reversed'
    where id=ledger;
    perform public.onexa_post_payroll_run(run_id,e,b,'2026-11');
    raise exception 'G37_REVERSED_JOURNAL_REPLAY_ACCEPTED_AS_POSTED';
  exception when others then
    if sqlerrm<>'ONEXA_PAYROLL_POSTING_RETRY_CONFLICT' then raise; end if;
  end;

  if (select count(*) from public.onexa_journal_headers) <> before_journals+1
    or (select count(*) from public.onexa_payroll_posting_runs
        where payroll_run_id=run_id)<>1
    or (select count(*) from public.onexa_posting_registry
        where source_document_type='payroll_run'
          and source_document_id=run_id::text)<>1 then
    raise exception 'G37_REPLAY_CREATED_DUPLICATE_PAYROLL_LEDGER_OR_REGISTRY';
  end if;

  raise notice 'Real Gate37 + real strict B4 smoke passed: paid, exact halalas, tenant isolation, unchanged retry, drift/period rejection';
end;
$gate37$;

-- The preceding tests run as the disposable database owner. Exercise the
-- real view and RPC ACLs as the actual authenticated PostgreSQL role too.
-- The fixture intentionally allows broad parent reads; the views must
-- independently constrain their results even under these loose grants.
delete from public.fixture_module_grants
where tenant_id='tenant-smoke-A'
  and user_id='a0000000-0000-4000-8000-000000000013'
  and module_key='people' and action in ('read','post');

set local role authenticated;
do $gate37_read_acl$
declare
  a constant uuid := 'a0000000-0000-4000-8000-000000009037';
  e constant uuid := 'a0000000-0000-4000-8000-000000000001';
  b constant uuid := 'a0000000-0000-4000-8000-000000000002';
begin
  if current_user <> 'authenticated' then
    raise exception 'G37_AUTHENTICATED_ROLE_REQUIRED';
  end if;
  perform set_config('test.tenant_id','tenant-smoke-A',true);
  perform set_config('test.user_id','a0000000-0000-4000-8000-000000000011',true);
  if (select reconciliation_status from public.onexa_payroll_accounting_reconciliation
      where payroll_run_id=a) is distinct from 'reconciled' then
    raise exception 'G37_AUTHORIZED_READER_CANNOT_RECONCILE';
  end if;
  if exists (select 1 from public.onexa_payroll_posting_configuration_gaps
      where tenant_id<>'tenant-smoke-A') then
    raise exception 'G37_CONFIGURATION_FOREIGN_TENANT_EXPOSED';
  end if;
  perform set_config('test.tenant_id','tenant-smoke-B',true);
  perform set_config('test.user_id','b0000000-0000-4000-8000-000000000011',true);
  if exists (select 1 from public.onexa_payroll_accounting_reconciliation
      where payroll_run_id=a)
    or exists (select 1 from public.onexa_payroll_posting_runs where payroll_run_id=a) then
    raise exception 'G37_AUTHENTICATED_FOREIGN_PAYROLL_EXPOSED';
  end if;
  if (select count(*) from public.onexa_payroll_posting_configuration_gaps
      where tenant_id='tenant-smoke-B') <> 4
    or exists (select 1 from public.onexa_payroll_posting_configuration_gaps
      where tenant_id<>'tenant-smoke-B') then
    raise exception 'G37_CONFIGURATION_TENANT_FILTER_FAILED';
  end if;
  perform set_config('test.tenant_id','tenant-smoke-A',true);
  perform set_config('test.user_id','a0000000-0000-4000-8000-000000000013',true);
  if exists (select 1 from public.onexa_payroll_accounting_reconciliation)
    or exists (select 1 from public.onexa_payroll_posting_configuration_gaps)
    or exists (select 1 from public.onexa_payroll_posting_runs) then
    raise exception 'G37_PAYROLL_READ_WITHOUT_MODULE_PERMISSION';
  end if;
  begin
    perform public.onexa_post_payroll_run(a,e,b,'2026-11');
    raise exception 'G37_PAYROLL_POST_WITHOUT_MODULE_PERMISSION';
  exception when others then
    if sqlerrm <> 'ONEXA_PAYROLL_POST_NOT_AUTHORIZED' then raise; end if;
  end;
  perform set_config('test.tenant_id','',true);
  if exists (select 1 from public.onexa_payroll_accounting_reconciliation)
    or exists (select 1 from public.onexa_payroll_posting_configuration_gaps) then
    raise exception 'G37_PAYROLL_READ_WITHOUT_TENANT';
  end if;
  if has_table_privilege('authenticated','public.onexa_payroll_posting_runs','INSERT,UPDATE,DELETE')
    or has_table_privilege('anon','public.onexa_payroll_accounting_reconciliation','SELECT')
    or has_table_privilege('anon','public.onexa_payroll_posting_configuration_gaps','SELECT')
    or has_function_privilege('anon','public.onexa_post_payroll_run(uuid,uuid,uuid,text)','EXECUTE') then
    raise exception 'G37_UNSAFE_EFFECTIVE_ACL';
  end if;
end;
$gate37_read_acl$;
reset role;
rollback;
