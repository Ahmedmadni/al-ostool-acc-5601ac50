-- REVIEW ONLY. Final locked posting contract for the future atomic publisher.
-- This private helper never writes ledger or stock and never issues a permit.
-- The unconditional journal hold remains in force.
begin;
create or replace function onexa_private.inventory_adjustment_publish_contract(_proposal_id uuid)
returns jsonb language plpgsql volatile security invoker set search_path=pg_catalog,public as $contract$
declare
 _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id();
 _p public.onexa_inventory_adjustment_proposals%rowtype;
 _h public.onexa_inventory_adjustment_handoffs%rowtype;
 _l public.onexa_inventory_adjustment_documents%rowtype;
 _d public.onexa_business_documents%rowtype;
 _line public.onexa_business_document_lines%rowtype;
 _i public.onexa_approval_instances%rowtype;
 _w public.onexa_approval_workflows%rowtype;
 _stock public.onexa_inventory_balances%rowtype;
 _e jsonb; _sim jsonb; _steps jsonb; _expected jsonb;
 _q numeric(20,6); _v numeric(20,4); _unit numeric(20,6);
 _dimensions jsonb; _lines jsonb; _idx integer;
begin
 if _actor is null or nullif(_tenant,'') is null or onexa_private.is_active_member(_actor) is not true
 or onexa_private.has_module_action(_actor,'finance','post') is not true
 or onexa_private.has_module_action(_actor,'inventory','post') is not true
 or onexa_private.has_module_action(_actor,'finance','create') is not true
 or onexa_private.has_module_action(_actor,'finance','read') is not true
 or onexa_private.has_module_action(_actor,'inventory','read') is not true
 or onexa_private.has_module_action(_actor,'sales','read') is not true
 or onexa_private.has_module_action(_actor,'procurement','read') is not true
 then raise exception 'ONEXA_ADJUSTMENT_PUBLISH_FORBIDDEN'; end if;
 select * into _p from public.onexa_inventory_adjustment_proposals where id=_proposal_id and tenant_id=_tenant for update;
 if not found then raise exception 'ONEXA_ADJUSTMENT_PROPOSAL_NOT_FOUND'; end if;
 if _p.cancelled_at is not null or _p.status is distinct from 'reviewed' then raise exception 'ONEXA_ADJUSTMENT_REVIEW_REQUIRED'; end if;
 select * into strict _l from public.onexa_inventory_adjustment_documents where proposal_id=_p.id and tenant_id=_tenant;
 select * into strict _h from public.onexa_inventory_adjustment_handoffs where id=_l.handoff_id and tenant_id=_tenant;
 if _actor in (_p.submitted_by,_p.reviewed_by,_l.created_by) then raise exception 'ONEXA_ADJUSTMENT_PUBLISH_FORBIDDEN'; end if;
 -- Acquire exclusive balance lock before the preview helper takes SHARE locks.
 -- Keep the same parent-first order as the review path.
 perform 1 from public.onexa_inventory_count_reviews where id=_p.review_id and tenant_id=_tenant for share;
 select * into _stock from public.onexa_inventory_balances where tenant_id=_tenant
 and legal_entity_id=_p.legal_entity_id and branch_id=_p.branch_id and warehouse_id=_p.warehouse_id
 and item_id=_p.item_id and valuation_currency=_p.currency for update;
 if not found then raise exception 'ONEXA_INVENTORY_COUNT_BALANCE_UNAVAILABLE'; end if;
 _e:=onexa_private.inventory_adjustment_proposal_evidence(_p.review_id,_p.period_code,_p.accounting_date,_p.offset_account_code,_p.reason);
 if _e is distinct from _p.evidence then raise exception 'ONEXA_ADJUSTMENT_PREVIEW_CHANGED'; end if;
 _sim:=public.onexa_inventory_adjustment_posting_precheck(_p.id);
 _q:=(_sim->>'quantity_delta')::numeric; _v:=(_sim->>'value_delta')::numeric;
 _unit:=(_sim->>'movement_unit_cost')::numeric;
 if _q is null or _v is null or _unit is null or _q=0 or _v=0 or sign(_q)<>sign(_v)
 or _stock.quantity_on_hand+_q is distinct from (_h.source_envelope->>'after_quantity')::numeric
 or _stock.inventory_value+_v is distinct from (_h.source_envelope->>'after_value')::numeric
 or _q is distinct from (_h.source_envelope->>'quantity_delta')::numeric
 or _v is distinct from (_h.source_envelope->>'value_delta')::numeric
 or _unit is distinct from (_h.source_envelope->>'movement_unit_cost')::numeric
 or _e->'lines' is distinct from _h.source_envelope->'journal_lines'
 then raise exception 'ONEXA_ADJUSTMENT_PUBLISH_EVIDENCE_CHANGED'; end if;
 -- No rounding or rounding-difference account may be invented by the engine.
 -- Conservative first release contract: SAR whole halalas only.
 if _p.currency is distinct from 'SAR' or _v<>round(_v,2)
 then raise exception 'ONEXA_ADJUSTMENT_PUBLISH_CURRENCY_PRECISION_UNSUPPORTED'; end if;
 select * into _w from public.onexa_approval_workflows where id=_h.workflow_id and tenant_id=_tenant
 and process_key='inventory_adjustment' and is_active for share;
 if not found then raise exception 'ONEXA_ADJUSTMENT_WORKFLOW_CHANGED'; end if;
 perform 1 from public.onexa_approval_workflow_steps where workflow_id=_w.id and tenant_id=_tenant order by step_order for share;
 select jsonb_agg(to_jsonb(s) order by s.step_order) into _steps from public.onexa_approval_workflow_steps s where workflow_id=_w.id and tenant_id=_tenant;
 if to_jsonb(_w)||jsonb_build_object('steps',_steps) is distinct from _h.workflow_snapshot
 or jsonb_array_length(_steps) is distinct from 3 then raise exception 'ONEXA_ADJUSTMENT_WORKFLOW_CHANGED'; end if;
 if _actor is distinct from (_steps->2->>'assignee_user_id')::uuid
 or _steps->2->>'action_key' is distinct from 'post'
 or _actor in ((_steps->0->>'assignee_user_id')::uuid,(_steps->1->>'assignee_user_id')::uuid)
 then raise exception 'ONEXA_ADJUSTMENT_PUBLISH_FORBIDDEN'; end if;
 perform pg_advisory_xact_lock(hashtextextended(_tenant||':approval:'||_l.document_id::text,0));
 select * into strict _d from public.onexa_business_documents where id=_l.document_id and tenant_id=_tenant for update;
 select * into strict _i from public.onexa_approval_instances where document_id=_d.id and tenant_id=_tenant for update;
 if _d.status is distinct from 'approved' or _d.document_type is distinct from 'inventory_adjustment'
 or _d.module_key is distinct from 'inventory' or _d.revision is distinct from 1
 or _d.posted_journal_id is not null or _d.legal_entity_id is distinct from _p.legal_entity_id
 or _d.branch_id is distinct from _p.branch_id or _d.currency is distinct from _p.currency
 or _d.accounting_date is distinct from _p.accounting_date or _d.gross_total is distinct from abs(_v)
 or _d.subtotal is distinct from abs(_v) or _d.tax_total is distinct from 0::numeric or _d.discount_total is distinct from 0::numeric
 or _d.created_by is distinct from _l.created_by or _d.approved_by is distinct from (_steps->1->>'assignee_user_id')::uuid
 or _d.source_snapshot is distinct from _h.source_envelope||jsonb_build_object('handoff_id',_h.id)
 or _i.status is distinct from 'awaiting_post' or _i.workflow_id is distinct from _h.workflow_id
 or _i.workflow_version is distinct from _h.workflow_version or _i.workflow_snapshot is distinct from _h.workflow_snapshot
 or _i.current_step_id is distinct from (_steps->2->>'id')::uuid
 or _i.current_step_order is distinct from (_steps->2->>'step_order')::integer
 or _i.started_by is distinct from _l.created_by
 then raise exception 'ONEXA_ADJUSTMENT_PUBLISH_APPROVAL_INVALID'; end if;
 if (select count(*) from public.onexa_approval_decisions where instance_id=_i.id)<>2
 then raise exception 'ONEXA_ADJUSTMENT_PUBLISH_HISTORY_INVALID'; end if;
 for _idx in 0..1 loop
 _expected:=_steps->_idx;
 if not exists(select 1 from public.onexa_approval_decisions x where x.instance_id=_i.id and x.tenant_id=_tenant
 and x.document_id=_d.id and x.step_id=(_expected->>'id')::uuid and x.step_order=(_expected->>'step_order')::integer
 and x.actor_user_id=(_expected->>'assignee_user_id')::uuid and x.step_snapshot=_expected
 and x.decision='approved' and nullif(btrim(x.reason),'') is not null)
 then raise exception 'ONEXA_ADJUSTMENT_PUBLISH_HISTORY_INVALID'; end if;
 end loop;
 select * into strict _line from public.onexa_business_document_lines where id=_l.line_id and document_id=_d.id and tenant_id=_tenant for share;
 if (select count(*) from public.onexa_business_document_lines where document_id=_d.id)<>1
 or _line.item_id is distinct from _p.item_id or _line.warehouse_id is distinct from _p.warehouse_id
 or _line.quantity is distinct from abs(_q) or _line.unit_price is distinct from _unit
 or _line.net_amount is distinct from abs(_v) or _line.gross_amount is distinct from abs(_v)
 or _line.tax_amount is distinct from 0::numeric or _line.discount_amount is distinct from 0::numeric
 then raise exception 'ONEXA_ADJUSTMENT_PUBLISH_LINE_INVALID'; end if;
 if exists(select 1 from public.onexa_inventory_movements where tenant_id=_tenant and source_document_id=_d.id)
 or exists(select 1 from public.onexa_journal_headers where tenant_id=_tenant and source_document_id=_d.id::text)
 or exists(select 1 from public.onexa_posting_registry where tenant_id=_tenant and source_document_id=_d.id::text)
 then raise exception 'ONEXA_ADJUSTMENT_PUBLISH_PARTIAL_RECEIPT'; end if;
 _dimensions:=jsonb_build_object('legalEntity',_p.legal_entity_id,'branch',_p.branch_id,'warehouse',_p.warehouse_id,'item',_p.item_id);
 select jsonb_agg(jsonb_build_object('account_code',x->>'account_code','debit',(x->>'debit')::numeric,
 'credit',(x->>'credit')::numeric,'dimensions',_dimensions) order by ordinality)
 into _lines from jsonb_array_elements(_e->'lines') with ordinality as t(x,ordinality);
 if jsonb_array_length(_lines) is distinct from 2
 or (select sum((x->>'debit')::numeric) from jsonb_array_elements(_lines)x) is distinct from abs(_v)
 or (select sum((x->>'credit')::numeric) from jsonb_array_elements(_lines)x) is distinct from abs(_v)
 then raise exception 'ONEXA_ADJUSTMENT_PUBLISH_GL_INVALID'; end if;
 return jsonb_build_object('contract','inventory-adjustment-publish-v1','tenant_id',_tenant,
 'proposal_id',_p.id,'handoff_id',_h.id,'document_id',_d.id,'line_id',_line.id,'approval_instance_id',_i.id,
 'actor_id',_actor,'legal_entity_id',_p.legal_entity_id,'branch_id',_p.branch_id,'warehouse_id',_p.warehouse_id,
 'item_id',_p.item_id,'currency',_p.currency,'period_code',_p.period_code,'accounting_date',_p.accounting_date,
 'movement_type',case when _q<0 then 'adjustment_out' else 'adjustment_in' end,
 'quantity_delta',_q::text,'value_delta',_v::text,'unit_cost',_unit::text,
 'before_quantity',_stock.quantity_on_hand::text,'before_value',_stock.inventory_value::text,
 'after_quantity',(_stock.quantity_on_hand+_q)::text,'after_value',(_stock.inventory_value+_v)::text,
 'journal_lines',_lines,'posting_authorized',false,'posted',false);
end;
$contract$;
revoke all on function onexa_private.inventory_adjustment_publish_contract(uuid) from public,anon,authenticated;
commit;
