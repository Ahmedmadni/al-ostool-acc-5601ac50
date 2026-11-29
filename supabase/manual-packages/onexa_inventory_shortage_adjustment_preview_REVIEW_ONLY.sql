-- REVIEW ONLY. Proposed shortage journal, no persistence or posting.
-- The expense account is explicitly proposed by finance; not a default.
begin;
create or replace function public.onexa_preview_inventory_shortage_adjustment(
 _review_id uuid,_period_code text,_accounting_date date,_expense_account_code text,_reason text
) returns jsonb language plpgsql stable security invoker set search_path=pg_catalog,public
as $draft$
declare
 _tenant text:=onexa_private.claim_tenant_id();
 _actor uuid:=auth.uid();
 _review public.onexa_inventory_count_reviews%rowtype;
 _fresh jsonb;
 _stock_account text;
 _expense text:=btrim(_expense_account_code);
 _amount numeric(20,4);
 _quantity numeric(20,6);
begin
 if _actor is null or nullif(_tenant,'') is null or onexa_private.is_active_member(_actor) is not true
 or onexa_private.has_module_action(_actor,'finance','create') is not true
 or onexa_private.has_module_action(_actor,'finance','read') is not true
 or onexa_private.has_module_action(_actor,'inventory','read') is not true
 or onexa_private.has_module_action(_actor,'sales','read') is not true
 or onexa_private.has_module_action(_actor,'procurement','read') is not true then
  raise exception 'ONEXA_COUNT_ADJUSTMENT_PREVIEW_FORBIDDEN';
 end if;
 if _period_code is null or _period_code !~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
 or _accounting_date is null or nullif(_expense,'') is null
 or nullif(btrim(_reason),'') is null or length(_reason)>1000 then
  raise exception 'ONEXA_COUNT_ADJUSTMENT_INPUT_INVALID';
 end if;
 select * into _review from public.onexa_inventory_count_reviews where id=_review_id and tenant_id=_tenant;
 if not found then raise exception 'ONEXA_COUNT_REVIEW_NOT_FOUND'; end if;
 if _review.status is distinct from 'reviewed' or _review.reviewed_by is null
 or _review.reviewed_by=_review.submitted_by then raise exception 'ONEXA_COUNT_REVIEW_REQUIRED'; end if;
 if _review.evidence->>'difference_kind' is distinct from 'shortage' then
  raise exception 'ONEXA_COUNT_SHORTAGE_ONLY';
 end if;
 -- The UTC count date is a minimum floor, not a certified local cutoff.
 if _accounting_date<((_review.evidence->>'counted_at')::timestamptz at time zone 'UTC')::date
 or not exists(select 1 from public.onexa_fiscal_periods p where p.tenant_id=_tenant
 and p.legal_entity_id=_review.legal_entity_id and p.period_code=_period_code
 and p.status='open' and _accounting_date between p.starts_on and p.ends_on) then
  raise exception 'ONEXA_COUNT_ADJUSTMENT_PERIOD_INVALID';
 end if;
 _fresh:=public.onexa_preview_inventory_count(_review.legal_entity_id,_review.branch_id,_review.warehouse_id,
 _review.item_id,_review.currency,_review.evidence->>'counted_quantity',
 (_review.evidence->>'counted_at')::timestamptz,_review.reference,
 _review.evidence->>'recorded_quantity',_review.evidence->>'recorded_value',
 (_review.evidence->>'balance_updated_at')::timestamptz);
 if _fresh is distinct from _review.evidence then raise exception 'ONEXA_COUNT_REVIEW_EVIDENCE_CHANGED'; end if;
 _amount:=(_fresh->>'estimated_shortage_value')::numeric;
 _quantity:=-(_fresh->>'quantity_difference')::numeric;
 if _amount is null or _amount<=0 or _quantity is null or _quantity<=0 then
  raise exception 'ONEXA_COUNT_ADJUSTMENT_VALUE_UNAVAILABLE';
 end if;
 select min(m.account_code) into _stock_account
 from public.onexa_account_role_mappings m join public.chart_of_accounts a on a.tenant_id=m.tenant_id and a.code=m.account_code
 where m.tenant_id=_tenant and m.legal_entity_id=_review.legal_entity_id
 and m.account_role='inventory' and m.is_active and a.is_active
 and a.account_type::text='detail' and a.category::text='assets' having count(*)=1;
 if _stock_account is null or _stock_account=_expense or not exists(
 select 1 from public.chart_of_accounts a where a.tenant_id=_tenant and a.code=_expense
 and a.is_active and a.account_type::text='detail'
 and a.category::text in ('operating_expenses','other_expenses','cost_of_revenue')) then
  raise exception 'ONEXA_COUNT_ADJUSTMENT_ACCOUNT_INVALID';
 end if;
 return jsonb_build_object('source','INVENTORY_SHORTAGE_JOURNAL_PREVIEW',
 'review_id',_review.id,'reference',_review.reference,'legal_entity_id',_review.legal_entity_id,
 'branch_id',_review.branch_id,'warehouse_id',_review.warehouse_id,'item_id',_review.item_id,
 'currency',_review.currency,'period_code',_period_code,'accounting_date',_accounting_date,
 'reason',btrim(_reason),'shortage_quantity',_quantity::text,'estimated_amount',_amount::text,
 'lines',jsonb_build_array(jsonb_build_object('account_code',_expense,'debit',_amount::text,'credit','0.0000'),
 jsonb_build_object('account_code',_stock_account,'debit','0.0000','credit',_amount::text)),
 'reviewed_by',_review.reviewed_by,'mapping_requires_finance_confirmation',true,
 'opening_balance_certified',false,'physical_count_certified',false,'adjustment_authorized',false,'posted',false);
end;
$draft$;
revoke all on function public.onexa_preview_inventory_shortage_adjustment(uuid,text,date,text,text) from public,anon,authenticated;
grant execute on function public.onexa_preview_inventory_shortage_adjustment(uuid,text,date,text,text) to authenticated;
commit;
