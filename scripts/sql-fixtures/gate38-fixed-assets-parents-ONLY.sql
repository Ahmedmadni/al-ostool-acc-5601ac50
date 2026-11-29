-- Synthetic fixed asset register only; never hosted.
do $$ begin
 if current_database()<>'onexa_gate_test' or to_regclass('public.fixture_module_grants') is null then
   raise exception 'G38_DISPOSABLE_ONLY';
 end if;
end $$;
create table public.fixed_assets(
 id uuid primary key default gen_random_uuid(),tenant_id text not null,asset_code text,asset_name text not null,
 category text,project_id uuid,department_id uuid,purchase_date date,cost numeric(20,4),
 annual_depreciation numeric(20,4),accumulated_depreciation numeric(20,4),net_book_value numeric(20,4),
 useful_life_years numeric,status text,imported_by uuid
);
grant select on public.fixed_assets to authenticated;
insert into public.fixture_module_grants
select m.tenant_id,m.user_id,'assets',a.action
from public.onexa_workspace_memberships m cross join(values('read'),('post')) a(action)
on conflict do nothing;
