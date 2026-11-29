-- Disposable fixture only; minimal synthetic Gate35 posting receipt parent.
do $$ begin
 if current_database()<>'onexa_gate_test' or to_regclass('public.fixture_module_grants') is null then
   raise exception 'G39_DISPOSABLE_ONLY';
 end if;
end $$;
alter table public.onexa_business_documents add column if not exists due_date date;
alter table public.onexa_account_role_mappings add column if not exists id uuid not null default gen_random_uuid();
create table public.onexa_sales_posting_runs(
 document_id uuid primary key references public.onexa_business_documents(id),
 tenant_id text not null,legal_entity_id uuid not null,journal_id uuid not null unique,
 source_revision integer not null,receivable_amount numeric(20,4) not null
);
grant select on public.onexa_sales_posting_runs to authenticated;
insert into public.fixture_module_grants
select m.tenant_id,m.user_id,'sales',a.action
from public.onexa_workspace_memberships m cross join(values('read'),('post')) a(action)
on conflict do nothing;

-- Minimal synthetic Gate36 posting receipt parent, same disposable database.
create table public.onexa_purchase_posting_runs(
 document_id uuid primary key references public.onexa_business_documents(id),
 tenant_id text not null,legal_entity_id uuid not null,journal_id uuid not null unique,
 source_revision integer not null,payable_amount numeric(20,4) not null
);
grant select on public.onexa_purchase_posting_runs to authenticated;
insert into public.fixture_module_grants
select m.tenant_id,m.user_id,'procurement',a.action
from public.onexa_workspace_memberships m cross join(values('read'),('post')) a(action)
on conflict do nothing;
