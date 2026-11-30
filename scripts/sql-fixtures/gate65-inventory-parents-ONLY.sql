-- Disposable synthetic inventory and APPROVAL STUB ONLY. This is NOT
-- Gate64 integration/UAT; use actual independent Staging to validate approvals.
do $$ begin
 if current_database()<>'onexa_gate_test' or to_regclass('public.fixture_module_grants') is null then
  raise exception 'G65_DISPOSABLE_ONLY';
 end if;
end $$;
alter table public.onexa_business_documents add column if not exists document_date date not null default current_date;
alter table public.onexa_business_document_lines add column if not exists warehouse_id uuid,
 add column if not exists quantity numeric(20,6),add column if not exists unit_price numeric(20,6),
 add column if not exists discount_amount numeric(20,4) not null default 0,
 add column if not exists line_number integer not null default 1,
 add column if not exists dimensions jsonb not null default '{}';
create table public.inventory_items(id uuid primary key,tenant_id text not null,is_active boolean not null default true);
create table public.inventory_warehouses(id uuid primary key,tenant_id text not null,is_active boolean not null default true);
create table if not exists public.onexa_inventory_balances (
  tenant_id text not null,
  legal_entity_id uuid not null references public.onexa_legal_entities(id),
  branch_id uuid not null references public.onexa_branches(id),
  warehouse_id uuid not null,
  item_id uuid not null,
  valuation_currency text not null check (valuation_currency ~ '^[A-Z]{3}$'),
  quantity_on_hand numeric(20, 6) not null default 0 check (quantity_on_hand >= 0),
  inventory_value numeric(20, 4) not null default 0 check (inventory_value >= 0),
  average_unit_cost numeric(20, 6) generated always as (
    case when quantity_on_hand = 0 then 0
         else round(inventory_value / quantity_on_hand, 6)
    end
  ) stored,
  updated_at timestamptz not null default now(),
  primary key (
    tenant_id, legal_entity_id, branch_id, warehouse_id, item_id, valuation_currency
  ),
  constraint onexa_inventory_balances_zero_pair check (
    quantity_on_hand > 0 or inventory_value = 0
  )
);

create table if not exists public.onexa_inventory_movements (
  id uuid primary key default gen_random_uuid(),
  tenant_id text not null,
  legal_entity_id uuid not null references public.onexa_legal_entities(id),
  branch_id uuid not null references public.onexa_branches(id),
  warehouse_id uuid not null,
  item_id uuid not null,
  valuation_currency text not null check (valuation_currency ~ '^[A-Z]{3}$'),
  movement_type text not null check (movement_type in (
    'opening', 'receipt', 'sale_issue', 'transfer_in', 'transfer_out',
    'adjustment_in', 'adjustment_out', 'reversal'
  )),
  quantity_delta numeric(20, 6) not null check (quantity_delta <> 0),
  unit_cost numeric(20, 6) not null check (unit_cost >= 0),
  value_delta numeric(20, 4) not null,
  source_document_id uuid not null references public.onexa_business_documents(id),
  source_document_line_id uuid not null references public.onexa_business_document_lines(id),
  source_revision integer not null check (source_revision > 0),
  journal_id uuid,
  occurred_at timestamptz not null default now(),
  created_by uuid not null,
  created_at timestamptz not null default now(),
  constraint onexa_inventory_movements_direction check (
    (quantity_delta > 0 and value_delta >= 0) or
    (quantity_delta < 0 and value_delta <= 0)
  ),
  unique (tenant_id, source_document_id, source_document_line_id, source_revision, movement_type)
);


create table public.inventory_receipts(id uuid);
create table public.inventory_receipt_lines(id uuid);
create table public.inventory_issues(id uuid);
create table public.inventory_issue_lines(id uuid);
create table public.inventory_stock_layers(id uuid);
-- Deliberately synthetic approval contract, not actual Gate64 behavior.
create function public.onexa_approval_separation_required(text,text) returns boolean language sql as $$ select true $$;
create function onexa_private.guard_approval_posting() returns trigger language plpgsql as $$ begin return new; end $$;
create trigger onexa_guard_approval_posting before update on public.onexa_business_documents
for each row execute function onexa_private.guard_approval_posting();
grant select on public.onexa_inventory_balances,public.onexa_inventory_movements to authenticated;
insert into public.fixture_module_grants
select m.tenant_id,m.user_id,'inventory',a.action from public.onexa_workspace_memberships m
cross join(values('read'),('post')) a(action) on conflict do nothing;

-- Synthetic permissions only; not production finance approval evidence.
insert into public.fixture_module_grants
select m.tenant_id,m.user_id,'inventory','create' from public.onexa_workspace_memberships m on conflict do nothing;
insert into public.fixture_module_grants
select m.tenant_id,m.user_id,'finance','approve' from public.onexa_workspace_memberships m on conflict do nothing;

insert into public.fixture_module_grants
select m.tenant_id,m.user_id,'finance','create' from public.onexa_workspace_memberships m on conflict do nothing;

-- Minimal synthetic workspace/profile surfaces for ACTUAL Gate62/63 SQL.
-- Never use these parents in Staging or production.
create table if not exists public.onexa_workspace(tenant_id text primary key);
alter table public.onexa_workspace_memberships add column if not exists role_key text not null default 'workspace_owner';
create table if not exists public.profiles(id uuid primary key);
alter table public.profiles add column if not exists tenant_id text,
 add column if not exists status text, add column if not exists department_id uuid,
 add column if not exists manager_id uuid;
alter table public.onexa_business_documents
 add column if not exists party_name_snapshot text,
 add column if not exists submitted_by uuid,add column if not exists submitted_at timestamptz,
 add column if not exists approved_by uuid,add column if not exists approved_at timestamptz,
 add column if not exists rejected_by uuid,add column if not exists rejected_at timestamptz;
-- Gate62 installs the real separation predicate before Gate65 compiles.
drop function public.onexa_approval_separation_required(text,text);
insert into public.fixture_module_grants
select m.tenant_id,m.user_id,p.module,p.action from public.onexa_workspace_memberships m
cross join(values('inventory','approve'),('inventory','submit'),('finance','post')) p(module,action) on conflict do nothing;

-- Additional Gate34 draft columns, synthetic parent only.
alter table public.onexa_business_documents add column if not exists cancelled_by uuid,add column if not exists cancelled_at timestamptz;
alter table public.onexa_business_document_lines add column if not exists description text not null default 'fixture';
