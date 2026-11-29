-- REVIEW ONLY: manual physical count comparison to the CURRENT recorded
-- inventory balance, not an adjustment, historic as-of report or approval.
begin;
create or replace function public.onexa_preview_inventory_count(
 _legal_entity_id uuid,_branch_id uuid,_warehouse_id uuid,_item_id uuid,_currency text,
 _counted_quantity text,_counted_at timestamptz,_reference text,
 _observed_quantity text,_observed_value text,_observed_updated_at timestamptz
) returns jsonb
language plpgsql stable security invoker
set search_path=pg_catalog,public
as $preview$
declare
 _tenant text:=onexa_private.claim_tenant_id();
 _actor uuid:=auth.uid();
 _stock record;
 _count numeric(20,6);
 _difference numeric;
 _shortage_value numeric;
begin
 if _actor is null or nullif(_tenant,'') is null
   or onexa_private.is_active_member(_actor) is not true
   or onexa_private.has_module_action(_actor,'inventory','read') is not true
   or onexa_private.has_module_action(_actor,'finance','read') is not true
   or onexa_private.has_module_action(_actor,'sales','read') is not true
   or onexa_private.has_module_action(_actor,'procurement','read') is not true then
   raise exception 'ONEXA_INVENTORY_COUNT_FORBIDDEN';
 end if;
 if _legal_entity_id is null or _branch_id is null or _warehouse_id is null or _item_id is null
   or _currency is null or _currency !~ '^[A-Z]{3}$'
   or _counted_quantity is null or _counted_quantity !~ '^[0-9]{1,14}([.][0-9]{1,6})?$'
   or _observed_quantity is null or _observed_quantity !~ '^[0-9]{1,14}([.][0-9]{1,6})?$'
   or _observed_value is null or _observed_value !~ '^[0-9]{1,16}([.][0-9]{1,4})?$'
   or nullif(btrim(_reference),'') is null or length(_reference)>200
   or _counted_at is null or _observed_updated_at is null or _counted_at>now() then
   raise exception 'ONEXA_INVENTORY_COUNT_INPUT_INVALID';
 end if;
 select r.*,b.updated_at into _stock
 from public.onexa_inventory_stock_rollforward r
 join public.onexa_inventory_balances b using(tenant_id,legal_entity_id,branch_id,warehouse_id,item_id,valuation_currency)
 where r.tenant_id=_tenant and r.legal_entity_id=_legal_entity_id and r.branch_id=_branch_id
   and r.warehouse_id=_warehouse_id and r.item_id=_item_id and r.valuation_currency=_currency;
 if not found then raise exception 'ONEXA_INVENTORY_COUNT_BALANCE_UNAVAILABLE'; end if;
 if _stock.diagnostic_status is distinct from 'recorded_movements_agree' then
   raise exception 'ONEXA_INVENTORY_COUNT_HISTORY_UNVERIFIED';
 end if;
 if _stock.updated_at is distinct from _observed_updated_at
   or _stock.recorded_quantity is distinct from _observed_quantity::numeric
   or _stock.recorded_value is distinct from _observed_value::numeric
   or _stock.updated_at>_counted_at
   or exists(select 1 from public.onexa_inventory_movements m
     where m.tenant_id=_tenant and m.legal_entity_id=_legal_entity_id and m.branch_id=_branch_id
       and m.warehouse_id=_warehouse_id and m.item_id=_item_id and m.valuation_currency=_currency
       and m.occurred_at>_counted_at) then
   raise exception 'ONEXA_INVENTORY_COUNT_STALE_SNAPSHOT';
 end if;
 _count:=_counted_quantity::numeric;
 _difference:=_count-_stock.recorded_quantity;
 -- Only a shortage can be estimated from the present carrying value.
 -- An excess needs independently approved valuation evidence.
 if _difference<0 then
   _shortage_value:=case when _count=0 then _stock.recorded_value
     else round(_stock.recorded_value/_stock.recorded_quantity*(-_difference),4) end;
 end if;
 return jsonb_build_object('source','MANUAL_COUNT_PREVIEW','legal_entity_id',_legal_entity_id,
  'branch_id',_branch_id,'warehouse_id',_warehouse_id,'item_id',_item_id,'currency',_currency,
  'counted_at',_counted_at,'reference',btrim(_reference),'balance_updated_at',_stock.updated_at,
  'recorded_quantity',_stock.recorded_quantity::text,'recorded_value',_stock.recorded_value::text,
  'counted_quantity',_count::text,'quantity_difference',_difference::text,
  'difference_kind',case when _difference<0 then 'shortage' when _difference>0 then 'excess' else 'none' end,
  'estimated_shortage_value',_shortage_value::text,
  'excess_valuation_required',_difference>0,
  'opening_balance_certified',false,'physical_count_certified',false,'adjustment_authorized',false);
end;
$preview$;
revoke all on function public.onexa_preview_inventory_count(uuid,uuid,uuid,uuid,text,text,timestamptz,text,text,text,timestamptz) from public,anon,authenticated;
grant execute on function public.onexa_preview_inventory_count(uuid,uuid,uuid,uuid,text,text,timestamptz,text,text,text,timestamptz) to authenticated;
-- Return exact decimal strings, rather than lossy JSON numeric amounts.
create or replace function public.onexa_inventory_count_snapshot(
 _legal_entity_id uuid,_branch_id uuid,_warehouse_id uuid,_item_id uuid,_currency text
) returns jsonb language plpgsql stable security invoker set search_path=pg_catalog,public
as $snapshot$
declare _stock record;
begin
 select r.*,b.updated_at into _stock
 from public.onexa_inventory_stock_rollforward r
 join public.onexa_inventory_balances b using(tenant_id,legal_entity_id,branch_id,warehouse_id,item_id,valuation_currency)
 where r.tenant_id=onexa_private.claim_tenant_id() and r.legal_entity_id=_legal_entity_id
 and r.branch_id=_branch_id and r.warehouse_id=_warehouse_id and r.item_id=_item_id and r.valuation_currency=_currency;
 if not found then raise exception 'ONEXA_INVENTORY_COUNT_BALANCE_UNAVAILABLE'; end if;
 if _stock.diagnostic_status is distinct from 'recorded_movements_agree' then
  raise exception 'ONEXA_INVENTORY_COUNT_HISTORY_UNVERIFIED'; end if;
 return jsonb_build_object('source','MANUAL_COUNT_SNAPSHOT','legal_entity_id',_legal_entity_id,
 'branch_id',_branch_id,'warehouse_id',_warehouse_id,'item_id',_item_id,'currency',_currency,
 'recorded_quantity',_stock.recorded_quantity::text,'recorded_value',_stock.recorded_value::text,
 'balance_updated_at',_stock.updated_at,'snapshot_at',statement_timestamp(),
 'opening_balance_certified',false,'physical_count_certified',false,'adjustment_authorized',false);
end;
$snapshot$;
revoke all on function public.onexa_inventory_count_snapshot(uuid,uuid,uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.onexa_inventory_count_snapshot(uuid,uuid,uuid,uuid,text) to authenticated;
commit;
