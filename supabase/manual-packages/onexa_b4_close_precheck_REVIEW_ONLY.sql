-- REVIEW ONLY. Read-only fiscal close diagnostics; does NOT close periods,
-- generate closing entries, certify opening balances, or grant authorization
-- to close. Independent restored Staging and finance/security approval required.
begin;
create or replace function public.onexa_b4_close_precheck(
  _legal_entity_id uuid, _period_code text
) returns jsonb
language plpgsql stable security definer
set search_path=pg_catalog,public
as $function$
declare
  _tenant text := onexa_private.claim_tenant_id();
  _actor uuid := auth.uid();
  _period public.onexa_fiscal_periods%rowtype;
  _currency text;
  _currency_count integer := 0;
  _invalid_currency_count integer := 0;
  _journal_count bigint := 0;
  _report jsonb;
  _pending_business bigint;
  _pending_manual bigint;
  _receipt_gaps bigint;
  _manual_period_gaps bigint;
  _prior_open bigint;
  _overlaps bigint;
begin
  if _actor is null or nullif(_tenant,'') is null
     or onexa_private.is_active_member(_actor) is not true
     or onexa_private.has_module_action(_actor,'finance','read') is not true
     or onexa_private.has_workspace_role(_actor,array['workspace_owner','finance_manager']) is not true then
    raise exception 'ONEXA_B4_CLOSE_PRECHECK_FORBIDDEN';
  end if;
  select p.* into _period from public.onexa_fiscal_periods p
  join public.onexa_legal_entities e on e.id=p.legal_entity_id and e.tenant_id=p.tenant_id
  where p.tenant_id=_tenant and p.legal_entity_id=_legal_entity_id and p.period_code=_period_code;
  if not found then raise exception 'ONEXA_B4_CLOSE_PRECHECK_PERIOD_NOT_FOUND'; end if;

  -- Inspect every recorded currency, not just the base currency chosen in UI.
  -- Never aggregate different currencies into one monetary total.
  for _currency in
    select distinct h.currency from public.onexa_journal_headers h
    where h.tenant_id=_tenant and h.legal_entity_id=_legal_entity_id
      and h.accounting_date<=_period.ends_on and h.state in ('posted','reversed')
  loop
    _currency_count:=_currency_count+1;
    if _currency is null or _currency !~ '^[A-Z]{3}$' then
      _invalid_currency_count:=_invalid_currency_count+1;
      continue;
    end if;
    begin
      _report:=public.onexa_b4_trial_balance(_legal_entity_id,_period_code,_currency);
      _journal_count:=_journal_count+(_report->>'journal_count')::bigint;
    exception when others then
      if sqlerrm <> 'ONEXA_B4_TB_LEDGER_INTEGRITY_FAILED' then raise; end if;
      _invalid_currency_count:=_invalid_currency_count+1;
    end;
  end loop;

  select count(*) into _pending_business from public.onexa_business_documents d
  where d.tenant_id=_tenant and d.legal_entity_id=_legal_entity_id
    and d.accounting_date<=_period.ends_on
    and d.status not in ('posted','reversed','cancelled','rejected');
  select count(*) into _pending_manual from public.onexa_manual_journals d
  where d.tenant_id=_tenant and d.legal_entity_id=_legal_entity_id
    and d.accounting_date<=_period.ends_on
    and d.status not in ('posted','reversed','cancelled','rejected');

  -- Document receipts are distinct from ledger-only checks: a missing
  -- publisher receipt must not disappear merely because GL balances.
  with sources as (
    select d.id,d.document_type source_type,d.revision,d.currency,
      d.accounting_date,d.posted_journal_id,d.status
    from public.onexa_business_documents d
    where d.tenant_id=_tenant and d.legal_entity_id=_legal_entity_id
      and d.accounting_date<=_period.ends_on and d.status in ('posted','reversed')
    union all
    select d.id,'manual_journal',d.revision,d.currency,
      d.accounting_date,d.posted_journal_id,d.status
    from public.onexa_manual_journals d
    where d.tenant_id=_tenant and d.legal_entity_id=_legal_entity_id
      and d.accounting_date<=_period.ends_on and d.status in ('posted','reversed')
  )
  select count(*) into _receipt_gaps from sources d
  where not exists (
    select 1 from public.onexa_journal_headers h
    where h.id=d.posted_journal_id and h.tenant_id=_tenant
      and h.legal_entity_id=_legal_entity_id and h.currency=d.currency
      and h.source_document_type=d.source_type and h.source_document_id=d.id::text
      and h.source_revision=d.revision and h.accounting_date=d.accounting_date
      and h.state in ('posted','reversed')
      and (d.status<>'reversed' or h.state='reversed')
  );

  select count(*) into _manual_period_gaps from public.onexa_manual_journals d
  where d.tenant_id=_tenant and d.legal_entity_id=_legal_entity_id
    and d.accounting_date<=_period.ends_on and d.status not in ('cancelled','rejected')
    and not exists (select 1 from public.onexa_fiscal_periods p
      where p.tenant_id=_tenant and p.legal_entity_id=_legal_entity_id
        and p.period_code=d.period_code and d.accounting_date between p.starts_on and p.ends_on);

  select count(*) into _prior_open from public.onexa_fiscal_periods p
  where p.tenant_id=_tenant and p.legal_entity_id=_legal_entity_id
    and p.ends_on<_period.starts_on and p.status is distinct from 'closed';
  select count(*) into _overlaps from public.onexa_fiscal_periods p
  where p.tenant_id=_tenant and p.legal_entity_id=_legal_entity_id and p.id<>_period.id
    and p.starts_on<=_period.ends_on and p.ends_on>=_period.starts_on;

  return jsonb_build_object(
    'source','B4_CLOSE_DIAGNOSTIC','legal_entity_id',_legal_entity_id,'period_code',_period_code,
    'period_status',_period.status,'starts_on',_period.starts_on,'ends_on',_period.ends_on,
    'currency_count',_currency_count,'invalid_currency_count',_invalid_currency_count,
    'verified_journal_count',_journal_count,'pending_business_documents',_pending_business,
    'pending_manual_journals',_pending_manual,'missing_or_wrong_receipts',_receipt_gaps,
    'manual_period_mismatches',_manual_period_gaps,'prior_unclosed_periods',_prior_open,
    'overlapping_periods',_overlaps,
    'observed_checks_clear',_currency_count>0 and _invalid_currency_count=0
      and _pending_business=0 and _pending_manual=0 and _receipt_gaps=0
      and _manual_period_gaps=0 and _prior_open=0 and _overlaps=0,
    -- Deliberately never claim a green authorization to close. Required
    -- reconciliations, cutoff, tax, source coverage and actual entity RBAC
    -- still require independent evidence.
    'manual_review_required',true,'close_authorized',false
  );
end;
$function$;
revoke all on function public.onexa_b4_close_precheck(uuid,text) from public,anon,authenticated;
grant execute on function public.onexa_b4_close_precheck(uuid,text) to authenticated;
commit;
