-- REVIEW ONLY: read-only report RPC candidate, not an automatic migration.
-- Independent restored Staging and finance/security acceptance required.
begin;
create or replace function public.onexa_b4_trial_balance(
  _legal_entity_id uuid, _period_code text, _currency text
) returns jsonb
language plpgsql stable security definer
set search_path=pg_catalog,public
as $function$
declare
  _tenant text := onexa_private.claim_tenant_id();
  _actor uuid := auth.uid();
  _period public.onexa_fiscal_periods%rowtype;
  _result jsonb;
begin
  if _actor is null or nullif(_tenant,'') is null
    or onexa_private.is_active_member(_actor) is not true
    or onexa_private.has_module_action(_actor,'finance','read') is not true then
    raise exception 'ONEXA_B4_TB_FORBIDDEN';
  end if;
  if _currency is null or _currency !~ '^[A-Z]{3}$' then
    raise exception 'ONEXA_B4_TB_CURRENCY_REQUIRED';
  end if;
  select p.* into _period
  from public.onexa_fiscal_periods p
  join public.onexa_legal_entities e on e.id=p.legal_entity_id and e.tenant_id=p.tenant_id
  where p.tenant_id=_tenant and p.legal_entity_id=_legal_entity_id
    and p.period_code=_period_code;
  if not found then raise exception 'ONEXA_B4_TB_PERIOD_NOT_FOUND'; end if;

  -- Include BOTH the original reversed journal and the dated contra journal.
  -- Omitting original reversed entries would rewrite history across periods.
  -- STABLE function + single SELECT uses a coherent read snapshot.
  with headers as (
    select h.* from public.onexa_journal_headers h
    where h.tenant_id=_tenant and h.legal_entity_id=_legal_entity_id
      and h.currency=_currency and h.accounting_date<=_period.ends_on
      and h.state in ('posted','reversed')
  ), line_facts as (
    select h.id, count(l.id) line_count,
      sum(l.debit) debit, sum(l.credit) credit,
      count(l.id) filter(where l.tenant_id is distinct from _tenant
        or l.debit is null or l.credit is null
        or not ((l.debit>0 and l.credit=0) or (l.credit>0 and l.debit=0))
        or (select count(*) from public.chart_of_accounts a
          where a.tenant_id=_tenant and a.code=l.account_code and a.account_type='detail'
          and a.category::text in ('assets','liabilities','equity','revenue','cost_of_revenue',
            'operating_expenses','other_income','other_expenses')) <> 1
        or (select count(*) from public.chart_of_accounts a
          where a.tenant_id=_tenant and a.code=l.account_code) <> 1) invalid_count
    from headers h left join public.onexa_journal_lines l on l.journal_id=h.id
    group by h.id
  ), invalid as (
    select h.id from headers h join line_facts f on f.id=h.id
    left join public.onexa_fiscal_periods p on p.id=h.fiscal_period_id
    where f.line_count<2 or f.invalid_count<>0
      or h.total_debit is distinct from h.total_credit or h.total_debit<=0
      or f.debit is distinct from h.total_debit or f.credit is distinct from h.total_credit
      or p.id is null or p.tenant_id is distinct from _tenant
      or p.legal_entity_id is distinct from _legal_entity_id
      or h.accounting_date not between p.starts_on and p.ends_on
      or not exists (select 1 from public.onexa_posting_registry r
        where r.journal_id=h.id and r.tenant_id=_tenant
          and r.legal_entity_id=_legal_entity_id
          and r.source_document_type=h.source_document_type
          and r.source_document_id=h.source_document_id and r.source_revision=h.source_revision
          and r.idempotency_key=concat_ws(':','onexa-posting-v1',_tenant,_legal_entity_id::text,
            h.source_document_type,h.source_document_id,h.source_revision::text))
      or (h.state='reversed' and not exists (
        select 1 from public.onexa_journal_headers rev
        where rev.id=h.reversal_journal_id and rev.reversal_of_id=h.id
          and rev.tenant_id=_tenant and rev.legal_entity_id=_legal_entity_id
          and rev.currency=h.currency and rev.state='posted'
          and rev.source_document_type='journal_reversal'
          and rev.source_document_id=h.id::text and rev.source_revision=1
          and rev.total_debit=h.total_credit and rev.total_credit=h.total_debit))
      or (h.source_document_type='journal_reversal' and not exists (
        select 1 from public.onexa_journal_headers orig
        where orig.id=h.reversal_of_id and orig.reversal_journal_id=h.id
          and orig.tenant_id=_tenant and orig.legal_entity_id=_legal_entity_id
          and orig.currency=h.currency and orig.state='reversed'
          and orig.source_document_type<>'journal_reversal'
          and h.source_document_id=orig.id::text and h.source_revision=1
          and orig.total_debit=h.total_credit and orig.total_credit=h.total_debit))
  ), accounts as (
    select l.account_code,a.category::text category,
      coalesce(sum(l.debit-l.credit) filter(where h.accounting_date<_period.starts_on),0) opening,
      coalesce(sum(l.debit) filter(where h.accounting_date>=_period.starts_on),0) movement_debit,
      coalesce(sum(l.credit) filter(where h.accounting_date>=_period.starts_on),0) movement_credit,
      sum(l.debit-l.credit) closing
    from headers h join public.onexa_journal_lines l on l.journal_id=h.id and l.tenant_id=_tenant
    join public.chart_of_accounts a on a.tenant_id=_tenant and a.code=l.account_code and a.account_type='detail'
    group by l.account_code,a.category
  )
  select jsonb_build_object(
    'source','B4_GL','legal_entity_id',_legal_entity_id,'period_code',_period_code,
    'currency',_currency,'starts_on',_period.starts_on,'ends_on',_period.ends_on,
    'period_status',_period.status,'journal_count',(select count(*) from headers),
    'invalid_journal_count',(select count(*) from invalid),
    'accounts',coalesce((select jsonb_agg(jsonb_build_object(
      'account_code',account_code,'category',category,'opening',opening::text,
      'movement_debit',movement_debit::text,'movement_credit',movement_credit::text,
      'closing',closing::text) order by account_code) from accounts),'[]'::jsonb),
    'opening_net',coalesce((select sum(opening) from accounts),0)::text,
    'movement_debit',coalesce((select sum(movement_debit) from accounts),0)::text,
    'movement_credit',coalesce((select sum(movement_credit) from accounts),0)::text,
    'closing_net',coalesce((select sum(closing) from accounts),0)::text
  ) into _result;
  if (_result->>'invalid_journal_count')::bigint<>0
    or (_result->>'opening_net')::numeric<>0 or (_result->>'closing_net')::numeric<>0
    or (_result->>'movement_debit')::numeric<>(_result->>'movement_credit')::numeric then
    raise exception 'ONEXA_B4_TB_LEDGER_INTEGRITY_FAILED';
  end if;
  return _result;
end;
$function$;
revoke all on function public.onexa_b4_trial_balance(uuid,text,text) from public,anon,authenticated;
grant execute on function public.onexa_b4_trial_balance(uuid,text,text) to authenticated;
commit;
