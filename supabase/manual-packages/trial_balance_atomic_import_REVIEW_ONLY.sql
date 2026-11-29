-- REVIEW ONLY: not an automatic hosted migration. Independent Staging must
-- verify actual legacy RLS, permission mappings, dependencies and rollback.
begin;
do $preflight$
begin
  if to_regclass('public.trial_balance_entries') is null
     or to_regclass('public.chart_of_accounts') is null
     or to_regprocedure('onexa_private.claim_tenant_id()') is null
     or to_regprocedure('onexa_private.is_active_member(uuid)') is null
     or to_regprocedure('public.has_permission(uuid,text,text)') is null then
    raise exception 'ONEXA_TB_IMPORT_PARENT_REQUIRED';
  end if;
end;
$preflight$;

create or replace function public.onexa_replace_imported_trial_balance(_period text, _rows jsonb)
returns integer
language plpgsql security definer
set search_path = pg_catalog, public
as $function$
declare
  _tenant text := onexa_private.claim_tenant_id();
  _actor uuid := auth.uid();
  _count integer;
  _inserted integer;
  _debit numeric;
  _credit numeric;
begin
  -- Legacy trial balance route belongs to assets; replacement is destructive,
  -- so require create/edit/delete explicitly, not just read.
  if _actor is null or nullif(_tenant,'') is null
     or onexa_private.is_active_member(_actor) is not true
     or public.has_permission(_actor,'assets','create') is not true
     or public.has_permission(_actor,'assets','edit') is not true
     or public.has_permission(_actor,'assets','delete') is not true then
    raise exception 'ONEXA_TB_IMPORT_FORBIDDEN';
  end if;
  if _period is null or _period !~ '^[1-9][0-9]{3}-(0[1-9]|1[0-2])$' then
    raise exception 'ONEXA_TB_IMPORT_PERIOD_INVALID';
  end if;
  if jsonb_typeof(_rows) is distinct from 'array' then
    raise exception 'ONEXA_TB_IMPORT_ROWS_INVALID';
  end if;
  _count := jsonb_array_length(_rows);
  if _count not between 1 and 10000 then
    raise exception 'ONEXA_TB_IMPORT_ROWS_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(_rows) r
    where jsonb_typeof(r) is distinct from 'object'
      or jsonb_typeof(r->'account_code') is distinct from 'string'
      or nullif(btrim(r->>'account_code'),'') is null
      or jsonb_typeof(r->'debit') is distinct from 'string'
      or jsonb_typeof(r->'credit') is distinct from 'string'
      or (r->>'debit') !~ '^[0-9]{1,12}([.][0-9]{1,2})?$'
      or (r->>'credit') !~ '^[0-9]{1,12}([.][0-9]{1,2})?$'
  ) then
    raise exception 'ONEXA_TB_IMPORT_LINE_INVALID';
  end if;
  if (select count(distinct btrim(r->>'account_code')) from jsonb_array_elements(_rows) r) <> _count then
    raise exception 'ONEXA_TB_IMPORT_DUPLICATE_ACCOUNT';
  end if;
  select sum((r->>'debit')::numeric),sum((r->>'credit')::numeric)
    into _debit,_credit from jsonb_array_elements(_rows) r;
  if _debit <> _credit then
    raise exception 'ONEXA_TB_IMPORT_NOT_BALANCED';
  end if;
  -- Serialize replacements for this tenant/period. Source code/name/id are
  -- resolved exclusively against the same tenant's detail COA on the server.
  perform pg_advisory_xact_lock(hashtextextended('onexa-tb-import:' || _tenant || ':' || _period,0));
  -- Stabilize matching COA rows while replacing the snapshot.
  perform 1 from public.chart_of_accounts a
  where a.tenant_id=_tenant and a.code in (
    select btrim(r->>'account_code') from jsonb_array_elements(_rows) r
  ) for share;
  if exists (
    select 1 from jsonb_array_elements(_rows) r
    where (select count(*) from public.chart_of_accounts a
           where a.tenant_id=_tenant and a.code=btrim(r->>'account_code')
             and a.account_type='detail') <> 1
  ) then
    raise exception 'ONEXA_TB_IMPORT_ACCOUNT_INVALID';
  end if;

  delete from public.trial_balance_entries
  where tenant_id=_tenant and period=_period;

  insert into public.trial_balance_entries
    (tenant_id,period,account_id,account_code,account_name,account_type,debit,credit,balance,imported_by)
  select _tenant,_period,a.id,a.code,a.name_ar,a.category::text,
    (r->>'debit')::numeric,(r->>'credit')::numeric,
    (r->>'debit')::numeric-(r->>'credit')::numeric,_actor
  from jsonb_array_elements(_rows) r
  join public.chart_of_accounts a on a.tenant_id=_tenant
    and a.code=btrim(r->>'account_code') and a.account_type='detail';
  get diagnostics _inserted = row_count;
  if _inserted <> _count then
    raise exception 'ONEXA_TB_IMPORT_REPLACEMENT_INCOMPLETE';
  end if;
  return _inserted;
end;
$function$;
-- Candidate must ship together with the UI; do not permit old direct-write
-- clients to bypass serialization/validation after Staging approval.
revoke insert, update, delete, truncate on public.trial_balance_entries from public, anon, authenticated;
revoke all on function public.onexa_replace_imported_trial_balance(text,jsonb) from public, anon, authenticated;
grant execute on function public.onexa_replace_imported_trial_balance(text,jsonb) to authenticated;
commit;
