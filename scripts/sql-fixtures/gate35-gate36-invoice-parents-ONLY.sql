-- Extend the synthetic G35/G36 receipt parents for actual publisher tests.
do $$ begin
 if current_database()<>'onexa_gate_test' or to_regclass('public.fixture_module_grants') is null then raise exception 'G35_G36_DISPOSABLE_ONLY'; end if;
end $$;
alter table public.onexa_sales_posting_runs add column if not exists revenue_amount numeric(20,4) not null default 0,
 add column if not exists tax_amount numeric(20,4) not null default 0,
 add column if not exists inventory_cost numeric(20,4) not null default 0,
 add column if not exists posted_by uuid,add column if not exists posted_at timestamptz not null default now();
alter table public.onexa_purchase_posting_runs add column if not exists net_purchase_amount numeric(20,4) not null default 0,
 add column if not exists tax_amount numeric(20,4) not null default 0,
 add column if not exists inventory_amount numeric(20,4) not null default 0,
 add column if not exists expense_amount numeric(20,4) not null default 0,
 add column if not exists asset_amount numeric(20,4) not null default 0,
 add column if not exists posted_by uuid,add column if not exists posted_at timestamptz not null default now();
alter table public.onexa_business_document_lines add column if not exists account_role text;
