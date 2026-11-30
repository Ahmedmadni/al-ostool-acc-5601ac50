-- REVIEW ONLY. Reserve the dedicated adjustment source type without allowing
-- even a single adjustment journal. The atomic publisher is NOT installed.
-- Apply only after independently restored Staging approval; do not run in production.
begin;
set local lock_timeout='5s';
set local statement_timeout='120s';
do $preflight$
declare _actual text;
begin
 if to_regclass('public.onexa_journal_headers') is null
 or to_regclass('public.onexa_inventory_adjustment_documents') is null
 then raise exception 'ONEXA_ADJUSTMENT_B4_FOUNDATION_REQUIRED'; end if;
 select pg_get_constraintdef(oid,true) into _actual from pg_constraint
 where conrelid='public.onexa_journal_headers'::regclass
 and conname='onexa_journal_headers_source_document_type_check' and contype='c' and convalidated;
 if _actual is distinct from $constraint$CHECK (source_document_type = ANY (ARRAY['sales_invoice'::text, 'customer_receipt'::text, 'purchase_invoice'::text, 'supplier_payment'::text, 'inventory_receipt'::text, 'inventory_issue'::text, 'payroll_run'::text, 'fixed_asset_acquisition'::text, 'depreciation_run'::text, 'project_cost'::text, 'maintenance_work_order_cost'::text, 'lease_invoice'::text, 'lease_receipt'::text, 'fleet_trip_cost'::text, 'fuel_issue'::text, 'bank_transfer'::text, 'journal_reversal'::text, 'manual_journal'::text]))$constraint$
 then raise exception 'ONEXA_ADJUSTMENT_B4_SOURCE_ALLOWLIST_DRIFT'; end if;
 if exists(select 1 from pg_constraint where conrelid='public.onexa_journal_headers'::regclass
 and conname='onexa_journal_headers_source_document_type_check_adjustment')
 then raise exception 'ONEXA_ADJUSTMENT_B4_CONSTRAINT_CONFLICT'; end if;
end;
$preflight$;
-- Lock header writes before the guard and source constraint are changed.
lock table public.onexa_journal_headers in share row exclusive mode;
-- This guard is intentionally unconditional for the reserved source type.
-- No session flag, permission or submitted/approved status may bypass it.
create or replace function onexa_private.guard_unreleased_inventory_adjustment_journal()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $guard$
begin
 if tg_op<>'INSERT' then
 if old.source_document_type='inventory_adjustment' or exists(
 select 1 from public.onexa_inventory_adjustment_documents l
 where l.tenant_id=old.tenant_id and l.document_id::text=lower(btrim(old.source_document_id)))
 then raise exception 'ONEXA_ADJUSTMENT_ATOMIC_PUBLISHER_REQUIRED'; end if;
 if tg_op='DELETE' then return old; end if;
 end if;
 if new.source_document_type='inventory_adjustment' or exists(
 select 1 from public.onexa_inventory_adjustment_documents l
 where l.tenant_id=new.tenant_id and l.document_id::text=lower(btrim(new.source_document_id)))
 then raise exception 'ONEXA_ADJUSTMENT_ATOMIC_PUBLISHER_REQUIRED'; end if;
 return new;
end;
$guard$;
revoke all on function onexa_private.guard_unreleased_inventory_adjustment_journal() from public,anon,authenticated;
drop trigger if exists onexa_guard_unreleased_inventory_adjustment_journal on public.onexa_journal_headers;
create trigger onexa_guard_unreleased_inventory_adjustment_journal
before insert or update or delete on public.onexa_journal_headers
for each row execute function onexa_private.guard_unreleased_inventory_adjustment_journal();
-- Never silently reserve a source over pre-existing journal evidence.
do $existing$
begin
 if exists(select 1 from public.onexa_journal_headers j where j.source_document_type='inventory_adjustment'
 or exists(select 1 from public.onexa_inventory_adjustment_documents l where l.tenant_id=j.tenant_id
 and l.document_id::text=lower(btrim(j.source_document_id))))
 then raise exception 'ONEXA_ADJUSTMENT_EXISTING_JOURNAL_REVIEW_REQUIRED'; end if;
end;
$existing$;
alter table public.onexa_journal_headers add constraint onexa_journal_headers_source_document_type_check_adjustment
 CHECK (source_document_type = ANY (ARRAY['sales_invoice'::text, 'customer_receipt'::text, 'purchase_invoice'::text, 'supplier_payment'::text, 'inventory_receipt'::text, 'inventory_issue'::text, 'payroll_run'::text, 'fixed_asset_acquisition'::text, 'depreciation_run'::text, 'project_cost'::text, 'maintenance_work_order_cost'::text, 'lease_invoice'::text, 'lease_receipt'::text, 'fleet_trip_cost'::text, 'fuel_issue'::text, 'bank_transfer'::text, 'journal_reversal'::text, 'manual_journal'::text, 'inventory_adjustment'::text])) not valid;
alter table public.onexa_journal_headers validate constraint onexa_journal_headers_source_document_type_check_adjustment;
alter table public.onexa_journal_headers drop constraint onexa_journal_headers_source_document_type_check;
alter table public.onexa_journal_headers rename constraint onexa_journal_headers_source_document_type_check_adjustment to onexa_journal_headers_source_document_type_check;
commit;
