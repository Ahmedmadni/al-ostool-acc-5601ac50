-- Disposable only; synthetic legacy permissions and COA shape.
do $$ begin
 if current_database()<>'onexa_gate_test' or to_regclass('public.fixture_module_grants') is null then
   raise exception 'TB_IMPORT_DISPOSABLE_ONLY';
 end if;
end $$;
-- Real COA id is a referenced unique key; synthetic B4 parent uses tenant/code PK.
alter table public.chart_of_accounts add unique (id);
alter table public.chart_of_accounts add column name_ar text not null default 'Synthetic account';
create table public.trial_balance_entries(
 id uuid primary key default gen_random_uuid(),tenant_id text not null,period text not null,
 account_id uuid references public.chart_of_accounts(id),account_code text not null,
 account_name text not null,account_type text,debit numeric(15,2),credit numeric(15,2),
 balance numeric(15,2),imported_by uuid,imported_at timestamptz default now()
);
-- Stub legacy permission function ONLY if not already present in this fixture.
create or replace function public.has_permission(_user uuid,_module text,_action text)
returns boolean language sql stable security definer set search_path=pg_catalog,public as $$
 select onexa_private.has_module_action(_user,_module,_action)
$$;
grant select,insert,update,delete on public.trial_balance_entries to authenticated;
insert into public.fixture_module_grants
select 'tenant-smoke-A','a0000000-0000-4000-8000-000000000011'::uuid,'assets',a
from unnest(array['create','edit','delete']) a on conflict do nothing;
