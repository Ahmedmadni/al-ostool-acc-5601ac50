-- REVIEW ONLY. Simulate the exact stock and journal consequences of a
-- reviewed proposal. Never creates a business document, GL journal, movement,
-- approval instance or reservation. NOT a posting readiness certificate.
begin;
create or replace function public.onexa_inventory_adjustment_posting_precheck(_id uuid)
returns jsonb language plpgsql stable security invoker
set search_path=pg_catalog,public as $precheck$
declare
 _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id();
 _p public.onexa_inventory_adjustment_proposals%rowtype;
 _r public.onexa_inventory_count_reviews%rowtype;
 _b public.onexa_inventory_balances%rowtype;
 _fresh jsonb; _q numeric(20,6); _v numeric(20,4);
 _after_q numeric(20,6); _after_v numeric(20,4); _unit_cost numeric(20,6);
begin
 if _actor is null or nullif(_tenant,'') is null or onexa_private.is_active_member(_actor) is not true
 or onexa_private.has_module_action(_actor,'finance','create') is not true
 or onexa_private.has_module_action(_actor,'finance','read') is not true
 or onexa_private.has_module_action(_actor,'inventory','read') is not true
 or onexa_private.has_module_action(_actor,'sales','read') is not true
 or onexa_private.has_module_action(_actor,'procurement','read') is not true then
 raise exception 'ONEXA_ADJUSTMENT_PRECHECK_FORBIDDEN'; end if;
 select * into _p from public.onexa_inventory_adjustment_proposals where id=_id and tenant_id=_tenant;
 if not found then raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_NOT_FOUND'; end if;
 if _p.cancelled_at is not null then raise exception 'ONEXA_ADJUSTMENT_ALREADY_CANCELLED'; end if;
 if _p.status is distinct from 'reviewed' or _p.reviewed_by is null or _p.reviewed_by=_p.submitted_by
 or _p.evidence->'posted' is distinct from 'false'::jsonb
 or _p.evidence->'adjustment_authorized' is distinct from 'false'::jsonb then
 raise exception 'ONEXA_ADJUSTMENT_REVIEW_REQUIRED'; end if;
 select * into _r from public.onexa_inventory_count_reviews
 where id=_p.review_id and tenant_id=_tenant and legal_entity_id=_p.legal_entity_id
 and branch_id=_p.branch_id and warehouse_id=_p.warehouse_id and item_id=_p.item_id and currency=_p.currency;
 if not found or _r.status is distinct from 'reviewed' or _r.evidence->>'difference_kind' is distinct from _p.kind
 then raise exception 'ONEXA_ADJUSTMENT_COUNT_SCOPE_INVALID'; end if;
 if _p.kind='shortage' then
 _fresh:=public.onexa_preview_inventory_shortage_adjustment(_p.review_id,_p.period_code,_p.accounting_date,_p.offset_account_code,_p.reason);
 _q:=-(_fresh->>'shortage_quantity')::numeric;
 _v:=-(_fresh->>'estimated_amount')::numeric;
 elsif _p.kind='excess' then
 _fresh:=public.onexa_preview_inventory_excess_adjustment(_p.review_id,_p.period_code,_p.accounting_date,_p.offset_account_code,_p.reason);
 _q:=(_fresh->>'quantity')::numeric;
 _v:=(_fresh->>'amount')::numeric;
 else raise exception 'ONEXA_ADJUSTMENT_COUNT_SCOPE_INVALID'; end if;
 if _fresh is distinct from _p.evidence then raise exception 'ONEXA_ADJUSTMENT_PREVIEW_CHANGED'; end if;
 select * into _b from public.onexa_inventory_balances
 where tenant_id=_tenant and legal_entity_id=_p.legal_entity_id and branch_id=_p.branch_id
 and warehouse_id=_p.warehouse_id and item_id=_p.item_id and valuation_currency=_p.currency;
 if not found then raise exception 'ONEXA_INVENTORY_COUNT_BALANCE_UNAVAILABLE'; end if;
 if _b.quantity_on_hand is distinct from (_r.evidence->>'recorded_quantity')::numeric
 or _b.inventory_value is distinct from (_r.evidence->>'recorded_value')::numeric
 or _b.updated_at is distinct from (_r.evidence->>'balance_updated_at')::timestamptz then
 raise exception 'ONEXA_INVENTORY_COUNT_STALE_SNAPSHOT'; end if;
 _after_q:=_b.quantity_on_hand+_q; _after_v:=_b.inventory_value+_v;
 if _q is null or _v is null or _q=0 or _v=0 or sign(_q)<>sign(_v)
 or _after_q<0 or _after_v<0 or (_after_q=0 and _after_v<>0)
 or _after_q is distinct from (_r.evidence->>'counted_quantity')::numeric then
 raise exception 'ONEXA_ADJUSTMENT_STOCK_EFFECT_INVALID'; end if;
 _unit_cost:=round(abs(_v)/abs(_q),6);
 return jsonb_build_object('source','INVENTORY_ADJUSTMENT_POSTING_SIMULATION',
 'proposal_id',_p.id,'review_id',_r.id,'kind',_p.kind,'legal_entity_id',_p.legal_entity_id,
 'branch_id',_p.branch_id,'warehouse_id',_p.warehouse_id,'item_id',_p.item_id,'currency',_p.currency,
 'period_code',_p.period_code,'accounting_date',_p.accounting_date,'balance_updated_at',_b.updated_at,
 'before_quantity',_b.quantity_on_hand::text,'before_value',_b.inventory_value::text,
 'quantity_delta',_q::text,'value_delta',_v::text,'movement_unit_cost',_unit_cost::text,
 'after_quantity',_after_q::text,'after_value',_after_v::text,
 'journal_lines',_fresh->'lines',
 'actor_distinct_from_proposal_maker_and_reviewer',_actor<>_p.submitted_by and _actor<>_p.reviewed_by,
 'actor_has_post_permissions',onexa_private.has_module_action(_actor,'inventory','post') is true
 and onexa_private.has_module_action(_actor,'finance','post') is true,
 'snapshot_checked',true,'posting_authorized',false,'posted',false,
 'blocking_requirements',jsonb_build_array('DEDICATED_SOURCE_TYPE_AND_B4_ALLOWLIST_NOT_ACCEPTED',
 'GATE63_GATE64_ADJUSTMENT_LINK_NOT_ACCEPTED','ENTITY_SCOPE_AND_LOCAL_CUTOFF_NOT_ACCEPTED',
 'ATOMIC_PUBLISHER_AND_COMPENSATION_NOT_ACCEPTED','RESTORED_STAGING_NOT_ACCEPTED'));
end;
$precheck$;
revoke all on function public.onexa_inventory_adjustment_posting_precheck(uuid) from public,anon,authenticated;
grant execute on function public.onexa_inventory_adjustment_posting_precheck(uuid) to authenticated;
commit;
