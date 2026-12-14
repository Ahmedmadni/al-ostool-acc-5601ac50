-- Actual Gate65, strict B4 and Gate62/63; synthetic workspace parents and Gate64 trigger stub.
begin;
-- Disposable fault injection only: fail the final posted approval decision,
-- after balance/movement/journal writes. This trigger is rolled back.
create function pg_temp.fail_adjustment_post_decision() returns trigger language plpgsql as $fault$
begin
 if new.decision='posted' and current_setting('test.adjustment_fault',true)='on'
 and exists(select 1 from public.onexa_inventory_adjustment_documents where document_id=new.document_id)
 then raise exception 'G65_INJECTED_LATE_POST_FAILURE'; end if;
 return new;
end;
$fault$;
create trigger zz_test_fail_adjustment_post_decision before insert on public.onexa_approval_decisions
for each row execute function pg_temp.fail_adjustment_post_decision();
do $test$
declare
 e constant uuid:='a0000000-0000-4000-8000-000000000001';
 b constant uuid:='a0000000-0000-4000-8000-000000000002';
 item constant uuid:='a0000000-0000-4000-8000-000000009071';
 wh constant uuid:='a0000000-0000-4000-8000-000000009072';
 rec constant uuid:='a0000000-0000-4000-8000-000000009073';
 iss constant uuid:='a0000000-0000-4000-8000-000000009074';
 maker constant uuid:='a0000000-0000-4000-8000-000000000011';
 reviewer constant uuid:='a0000000-0000-4000-8000-000000000012';
 j uuid; k uuid; preview jsonb; observed_at timestamptz; count_review_id uuid; stale_review_id uuid; excess_review_id uuid; prior_journal_count bigint; proposal_id uuid; excess_proposal_id uuid; excess_preview jsonb; shortage_preview jsonb; current_period text; current_day date; replacement_review_id uuid; replacement_proposal_id uuid; simulation jsonb; handoff_id uuid; wf_id uuid; prior_doc_count bigint; adjustment_doc uuid; control_doc uuid; control_wf uuid; control_instance uuid; adjustment_instance uuid; review_step uuid; approve_step uuid; publish_contract jsonb; posted_adjustment uuid;
 published_excess_item constant uuid:='a0000000-0000-4000-8000-000000009081';
 published_excess_wh constant uuid:='a0000000-0000-4000-8000-000000009082';
 published_excess_receipt constant uuid:='a0000000-0000-4000-8000-000000009083';
 published_excess_review_id uuid; published_excess_proposal_id uuid; published_excess_doc uuid;
 published_excess_instance uuid; published_excess_receipt_journal uuid; published_excess_posted_journal uuid;
 published_excess_observed_at timestamptz; published_excess_preview jsonb;
begin
 if current_database()<>'onexa_gate_test' then raise exception 'G65_DISPOSABLE_ONLY'; end if;
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id',reviewer::text,true);
 insert into public.inventory_items(id,tenant_id) values(item,'tenant-smoke-A');
 insert into public.inventory_warehouses(id,tenant_id) values(wh,'tenant-smoke-A');
 insert into public.chart_of_accounts(tenant_id,code,category,account_type)
 values('tenant-smoke-A','G65-STOCK','assets','detail'),('tenant-smoke-A','G65-GRNI','liabilities','detail'),('tenant-smoke-A','G65-COST','cost_of_revenue','detail');
 insert into public.onexa_account_role_mappings(tenant_id,legal_entity_id,account_role,account_code)
 values('tenant-smoke-A',e,'inventory','G65-STOCK'),('tenant-smoke-A',e,'goods_received_not_invoiced','G65-GRNI'),
 ('tenant-smoke-A',e,'project_cost_cogs_or_expense','G65-COST')
 on conflict(tenant_id,legal_entity_id,account_role) do update set account_code=excluded.account_code,is_active=true;
 insert into public.onexa_business_documents(id,tenant_id,legal_entity_id,branch_id,document_type,module_key,status,currency,accounting_date,gross_total,subtotal,created_by,dimensions)
 values(rec,'tenant-smoke-A',e,b,'inventory_receipt','inventory','approved','SAR','2026-11-10',100,100,maker,'{}'),
       (iss,'tenant-smoke-A',e,b,'inventory_issue','inventory','approved','SAR','2026-11-11',20,20,maker,'{"costCenter":"SYNTH"}');
 insert into public.onexa_business_document_lines(tenant_id,document_id,item_id,warehouse_id,quantity,unit_price,tax_amount,net_amount,gross_amount)
 values('tenant-smoke-A',rec,item,wh,10,10,0,100,100),('tenant-smoke-A',iss,item,wh,4,5,0,20,20);
 j:=public.onexa_post_inventory_document(rec,'2026-11');
 k:=public.onexa_post_inventory_document(iss,'2026-11');
 if not exists(select 1 from public.onexa_inventory_balances s where s.item_id=item and s.quantity_on_hand=6 and s.inventory_value=60)
 or not exists(select 1 from public.onexa_inventory_document_reconciliation where document_id=iss and posted_inventory_value=40 and reconciliation_status='reconciled')
 or public.onexa_post_inventory_document(iss,'2026-11') is distinct from k then
  raise exception 'G65_WEIGHTED_AVERAGE_OR_REPLAY_FAILED'; end if;
 if not exists(select 1 from public.onexa_inventory_stock_rollforward
    where item_id=item and diagnostic_status='recorded_movements_agree'
      and quantity_difference=0 and value_difference=0
      and not opening_balance_certified and not physical_count_certified) then
   raise exception 'G65_ROLLFORWARD_FALSE_OR_MISSING'; end if;
 select updated_at into observed_at from public.onexa_inventory_balances where item_id=item;
 preview:=public.onexa_inventory_count_snapshot(e,b,wh,item,'SAR');
 if preview->>'source' is distinct from 'MANUAL_COUNT_SNAPSHOT'
 or (preview->>'recorded_quantity')::numeric<>6 or (preview->>'recorded_value')::numeric<>60
 or preview->>'adjustment_authorized' is distinct from 'false' then
   raise exception 'G65_COUNT_SNAPSHOT_INVALID'; end if;
 preview:=public.onexa_preview_inventory_count(e,b,wh,item,'SAR','5',now(),'synthetic count','6','60',observed_at);
 if preview->>'difference_kind' is distinct from 'shortage'
   or (preview->>'quantity_difference')::numeric<>-1
   or (preview->>'estimated_shortage_value')::numeric<>10
   or preview->>'adjustment_authorized' is distinct from 'false'
   or preview->>'physical_count_certified' is distinct from 'false' then
   raise exception 'G65_COUNT_SHORTAGE_PREVIEW_INVALID'; end if;
 preview:=public.onexa_preview_inventory_count(e,b,wh,item,'SAR','7',now(),'synthetic count','6','60',observed_at);
 if preview->>'difference_kind' is distinct from 'excess'
   or preview->>'estimated_shortage_value' is not null
   or preview->>'excess_valuation_required' is distinct from 'true' then
   raise exception 'G65_COUNT_EXCESS_VALUATION_GUESSED'; end if;
 begin
  perform public.onexa_preview_inventory_count(e,b,wh,item,'SAR','5',now(),'synthetic count','7','60',observed_at);
  raise exception 'G65_STALE_COUNT_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_INVENTORY_COUNT_STALE_SNAPSHOT' then raise; end if; end;
 if not exists(select 1 from public.onexa_inventory_balances where item_id=item and quantity_on_hand=6 and inventory_value=60) then
   raise exception 'G65_COUNT_PREVIEW_MUTATED_BALANCE'; end if;
 if public.onexa_inventory_count_review_permissions() is distinct from '{"read":true,"submit":true,"decide":true,"draft":true}'::jsonb then
  raise exception 'G65_REVIEW_PERMISSION_HINT_INVALID'; end if;
 count_review_id:=public.onexa_submit_inventory_count_review(e,b,wh,item,'SAR','5',now(),'review-1','6','60',observed_at);
 stale_review_id:=public.onexa_submit_inventory_count_review(e,b,wh,item,'SAR','7',now(),'review-2','6','60',observed_at);
 excess_review_id:=public.onexa_submit_inventory_count_review(e,b,wh,item,'SAR','8',now(),'review-excess','6','60',observed_at);
 begin
  perform public.onexa_decide_inventory_count_review(count_review_id,'reviewed','self review');
  raise exception 'G65_SELF_REVIEW_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_COUNT_REVIEW_SELF_REVIEW_FORBIDDEN' then raise; end if; end;
 begin
  perform public.onexa_submit_inventory_count_review(e,b,wh,item,'SAR','5',now(),'review-1','6','60',observed_at);
  raise exception 'G65_DUPLICATE_REFERENCE_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_COUNT_REVIEW_REFERENCE_ALREADY_USED' then raise; end if; end;
 perform set_config('test.user_id',maker::text,true);
 perform public.onexa_decide_inventory_count_review(count_review_id,'reviewed','synthetic independent review');
 perform public.onexa_decide_inventory_count_review(excess_review_id,'reviewed','synthetic independent excess count review');
 select count(*) into prior_journal_count from public.onexa_journal_headers;
 begin
  perform public.onexa_submit_excess_valuation(count_review_id,'12.345678','source','basis');
  raise exception 'G65_SHORTAGE_AS_EXCESS_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_EXCESS_REVIEW_REQUIRED' then raise; end if; end;
 perform public.onexa_submit_excess_valuation(excess_review_id,'12.345678','synthetic cost evidence','synthetic invoice cost basis');
 begin
  perform public.onexa_decide_excess_valuation(excess_review_id,'reviewed','self');
  raise exception 'G65_EXCESS_SELF_REVIEW_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_EXCESS_SELF_REVIEW_FORBIDDEN' then raise; end if; end;
 perform set_config('test.user_id',reviewer::text,true);
 begin
  update public.onexa_inventory_balances set updated_at=observed_at+interval '1 second' where item_id=item;
  begin
   perform public.onexa_decide_excess_valuation(excess_review_id,'reviewed','stale');
   raise exception 'G65_STALE_EXCESS_ACCEPTED';
  exception when others then if sqlerrm<>'ONEXA_INVENTORY_COUNT_STALE_SNAPSHOT' then raise; end if; end;
  raise exception 'G65_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_FIXTURE' then raise; end if; end;
 perform public.onexa_decide_excess_valuation(excess_review_id,'reviewed','independent valuation evidence review');
 if not exists(select 1 from public.onexa_inventory_excess_valuations where review_id=excess_review_id and status='reviewed'
 and quantity=2 and total_value=24.6914 and submitted_by=maker and reviewed_by=reviewer) then
 raise exception 'G65_EXCESS_VALUATION_WRONG'; end if;
 if (select count(*) from public.onexa_journal_headers)<>prior_journal_count or not exists(
 select 1 from public.onexa_inventory_balances where item_id=item and quantity_on_hand=6 and inventory_value=60) then
 raise exception 'G65_EXCESS_REVIEW_MUTATED_LEDGER'; end if;
 if has_table_privilege('authenticated','public.onexa_inventory_excess_valuations','INSERT')
 or has_table_privilege('authenticated','public.onexa_inventory_excess_valuations','UPDATE')
 or has_table_privilege('authenticated','public.onexa_inventory_excess_valuations','DELETE') then
 raise exception 'G65_EXCESS_DIRECT_WRITE_ALLOWED'; end if;
 perform set_config('test.user_id',maker::text,true);
 if not exists(select 1 from public.onexa_inventory_count_reviews where id=count_review_id and status='reviewed'
  and reviewed_by=maker and submitted_by=reviewer and evidence->'adjustment_authorized'='false'::jsonb) then
  raise exception 'G65_REVIEW_EVIDENCE_INVALID'; end if;
 -- Ensure a synthetic open period for the fixture count timestamp.
 insert into public.onexa_fiscal_periods(tenant_id,legal_entity_id,period_code,starts_on,ends_on,status)
 values('tenant-smoke-A',e,to_char(now() at time zone 'UTC','YYYY-MM'),
 date_trunc('month',now() at time zone 'UTC')::date,
 (date_trunc('month',now() at time zone 'UTC')+interval '1 month - 1 day')::date,'open')
 on conflict(tenant_id,legal_entity_id,period_code) do nothing;
 preview:=public.onexa_get_excess_valuation(excess_review_id);
 if jsonb_typeof(preview->'total_value') is distinct from 'string' or (preview->>'total_value')::numeric<>24.6914 then
 raise exception 'G65_EXCESS_EXACT_READ_FAILED'; end if;
 preview:=public.onexa_preview_inventory_excess_adjustment(excess_review_id,to_char(now() at time zone 'UTC','YYYY-MM'),(now() at time zone 'UTC')::date,'G65-GRNI','synthetic review-only offset');
 if preview->>'source' is distinct from 'INVENTORY_EXCESS_JOURNAL_PREVIEW' or preview->>'posted' is distinct from 'false'
 or preview->>'adjustment_authorized' is distinct from 'false' or (preview->>'amount')::numeric<>24.6914
 or preview->'lines'->0->>'account_code' is distinct from 'G65-STOCK' or preview->'lines'->1->>'account_code' is distinct from 'G65-GRNI' then raise exception 'G65_EXCESS_DRAFT_INVALID'; end if;
 begin
 perform public.onexa_preview_inventory_excess_adjustment(excess_review_id,to_char(now() at time zone 'UTC','YYYY-MM'),(now() at time zone 'UTC')::date,'G65-STOCK','wrong account');
 raise exception 'G65_EXCESS_WRONG_OFFSET_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_COUNT_ADJUSTMENT_ACCOUNT_INVALID' then raise; end if; end;
 preview:=public.onexa_preview_inventory_shortage_adjustment(count_review_id,to_char(now() at time zone 'UTC','YYYY-MM'),(now() at time zone 'UTC')::date,'G65-COST','synthetic shortage');
 if preview->>'source' is distinct from 'INVENTORY_SHORTAGE_JOURNAL_PREVIEW'
 or preview->>'adjustment_authorized' is distinct from 'false'
 or preview->>'posted' is distinct from 'false'
 or (preview->>'estimated_amount')::numeric<>10
 or preview->'lines'->0->>'account_code' is distinct from 'G65-COST'
 or preview->'lines'->1->>'account_code' is distinct from 'G65-STOCK'
 or (preview->'lines'->0->>'debit')::numeric<>(preview->'lines'->1->>'credit')::numeric then
  raise exception 'G65_ADJUSTMENT_DRAFT_INVALID'; end if;
 current_period:=to_char(now() at time zone 'UTC','YYYY-MM');current_day:=(now() at time zone 'UTC')::date;
 shortage_preview:=preview;
 excess_preview:=public.onexa_preview_inventory_excess_adjustment(excess_review_id,current_period,current_day,'G65-GRNI','synthetic review-only offset');
 begin
 perform public.onexa_submit_inventory_adjustment_proposal(count_review_id,current_period,current_day,'G65-COST','synthetic shortage',shortage_preview||'{"posted":true}'::jsonb);
 raise exception 'G65_TAMPERED_PROPOSAL_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_PREVIEW_CHANGED' then raise; end if; end;
 proposal_id:=public.onexa_submit_inventory_adjustment_proposal(count_review_id,current_period,current_day,'G65-COST','synthetic shortage',shortage_preview);
 begin
 perform public.onexa_submit_inventory_adjustment_proposal(excess_review_id,current_period,current_day,'G65-GRNI','synthetic review-only offset',excess_preview);
 raise exception 'G65_COMPETING_PROPOSAL_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_PROPOSAL_ALREADY_EXISTS_OR_SCOPE_HELD' then raise; end if; end;
 begin
 perform public.onexa_decide_inventory_adjustment_proposal(proposal_id,'reviewed','self');
 raise exception 'G65_ADJUSTMENT_SELF_REVIEW_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_SELF_REVIEW_FORBIDDEN' then raise; end if; end;
 perform set_config('test.user_id',reviewer::text,true);
 begin
 update public.onexa_fiscal_periods set status='closed' where tenant_id='tenant-smoke-A' and legal_entity_id=e and period_code=current_period;
 begin
 perform public.onexa_decide_inventory_adjustment_proposal(proposal_id,'reviewed','closed');
 raise exception 'G65_CLOSED_PERIOD_PROPOSAL_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_COUNT_ADJUSTMENT_PERIOD_INVALID' then raise; end if; end;
 raise exception 'G65_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_FIXTURE' then raise; end if; end;
 perform public.onexa_decide_inventory_adjustment_proposal(proposal_id,'rejected','synthetic conflict resolved by rejection');
 excess_proposal_id:=public.onexa_submit_inventory_adjustment_proposal(excess_review_id,current_period,current_day,'G65-GRNI','synthetic review-only offset',excess_preview);
 perform set_config('test.user_id',maker::text,true);
 perform public.onexa_decide_inventory_adjustment_proposal(excess_proposal_id,'reviewed','independent proposal review only');
 if not exists(select 1 from public.onexa_inventory_adjustment_proposals where id=excess_proposal_id and status='reviewed'
 and evidence->'posted'='false'::jsonb and evidence->'adjustment_authorized'='false'::jsonb and reviewed_by=maker and submitted_by=reviewer)
 or (select count(*) from public.onexa_journal_headers)<>prior_journal_count
 or not exists(select 1 from public.onexa_inventory_balances where item_id=item and quantity_on_hand=6 and inventory_value=60)
 then raise exception 'G65_PROPOSAL_REVIEW_INVALID_OR_MUTATED_LEDGER'; end if;
 -- Simulation must reproduce the independently reviewed increase exactly.
 simulation:=public.onexa_inventory_adjustment_posting_precheck(excess_proposal_id);
 if simulation->>'source' is distinct from 'INVENTORY_ADJUSTMENT_POSTING_SIMULATION'
 or simulation->>'posting_authorized' is distinct from 'false'
 or simulation->>'posted' is distinct from 'false'
 or simulation->>'actor_distinct_from_proposal_maker_and_reviewer' is distinct from 'false'
 or jsonb_array_length(simulation->'blocking_requirements')<>5
 or (simulation->>'quantity_delta')::numeric<>2 or (simulation->>'value_delta')::numeric<>24.6914
 or (simulation->>'after_quantity')::numeric<>8 or (simulation->>'after_value')::numeric<>84.6914
 or simulation->'journal_lines' is distinct from excess_preview->'lines'
 then raise exception 'G65_EXCESS_SIMULATION_INVALID'; end if;
 -- Cancellation releases the scope but preserves immutable original review.
 perform set_config('test.user_id',reviewer::text,true);
 begin
 perform public.onexa_cancel_reviewed_inventory_adjustment(excess_proposal_id,'self');
 raise exception 'G65_SELF_CANCELLATION_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_SELF_CANCELLATION_FORBIDDEN' then raise; end if; end;
 replacement_review_id:=public.onexa_submit_inventory_count_review(e,b,wh,item,'SAR','5',now(),'replacement-count','6','60',observed_at);
 perform set_config('test.user_id',maker::text,true);
 perform public.onexa_decide_inventory_count_review(replacement_review_id,'reviewed','replacement count review');
 preview:=public.onexa_preview_inventory_shortage_adjustment(replacement_review_id,current_period,current_day,'G65-COST','replacement shortage');
 begin
 perform public.onexa_submit_inventory_adjustment_proposal(replacement_review_id,current_period,current_day,'G65-COST','replacement shortage',preview);
 raise exception 'G65_REVIEWED_SCOPE_RELEASED_PREMATURELY';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_PROPOSAL_ALREADY_EXISTS_OR_SCOPE_HELD' then raise; end if; end;
 begin
 perform public.onexa_cancel_reviewed_inventory_adjustment(excess_proposal_id,' ');
 raise exception 'G65_EMPTY_CANCELLATION_REASON_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_CANCELLATION_REASON_REQUIRED' then raise; end if; end;
 perform set_config('test.tenant_id','tenant-smoke-B',true);
 perform set_config('test.user_id','b0000000-0000-4000-8000-000000000011',true);
 begin
 perform public.onexa_cancel_reviewed_inventory_adjustment(excess_proposal_id,'foreign');
 raise exception 'G65_CROSS_TENANT_CANCELLATION_ALLOWED';
 exception when others then if sqlerrm not in ('ONEXA_ADJUSTMENT_PROPOSAL_NOT_FOUND','ONEXA_ADJUSTMENT_CANCELLATION_FORBIDDEN') then raise; end if; end;
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id',maker::text,true);
 perform public.onexa_cancel_reviewed_inventory_adjustment(excess_proposal_id,'superseded by new count');
 if not exists(select 1 from public.onexa_inventory_adjustment_proposals where id=excess_proposal_id
 and status='reviewed' and reviewed_by=maker and review_note='independent proposal review only'
 and cancelled_by=maker and cancelled_at is not null and cancellation_reason='superseded by new count' and evidence=excess_preview)
 then raise exception 'G65_CANCELLATION_DESTROYED_EVIDENCE'; end if;
 begin
 perform public.onexa_cancel_reviewed_inventory_adjustment(excess_proposal_id,'repeat');
 raise exception 'G65_REPEAT_CANCELLATION_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_ALREADY_CANCELLED' then raise; end if; end;
 replacement_proposal_id:=public.onexa_submit_inventory_adjustment_proposal(replacement_review_id,current_period,current_day,'G65-COST','replacement shortage',preview);
 if replacement_proposal_id is null or (select count(*) from public.onexa_journal_headers)<>prior_journal_count
 or not exists(select 1 from public.onexa_inventory_balances where item_id=item and quantity_on_hand=6 and inventory_value=60)
 then raise exception 'G65_CANCEL_RELEASE_OR_LEDGER_INTEGRITY_FAILED'; end if;
 begin
 perform public.onexa_inventory_adjustment_posting_precheck(excess_proposal_id);
 raise exception 'G65_CANCELLED_PROPOSAL_SIMULATED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_ALREADY_CANCELLED' then raise; end if; end;
 begin
 perform public.onexa_inventory_adjustment_posting_precheck(replacement_proposal_id);
 raise exception 'G65_UNREVIEWED_PROPOSAL_SIMULATED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_REVIEW_REQUIRED' then raise; end if; end;
 perform set_config('test.user_id',reviewer::text,true);
 perform public.onexa_decide_inventory_adjustment_proposal(replacement_proposal_id,'reviewed','replacement proposal reviewed');
 simulation:=public.onexa_inventory_adjustment_posting_precheck(replacement_proposal_id);
 if (simulation->>'quantity_delta')::numeric<>-1 or (simulation->>'value_delta')::numeric<>-10
 or (simulation->>'after_quantity')::numeric<>5 or (simulation->>'after_value')::numeric<>50
 or simulation->>'posting_authorized' is distinct from 'false'
 or (select count(*) from public.onexa_journal_headers)<>prior_journal_count
 or not exists(select 1 from public.onexa_inventory_balances where item_id=item and quantity_on_hand=6 and inventory_value=60)
 then raise exception 'G65_SHORTAGE_SIMULATION_INVALID_OR_MUTATED_LEDGER'; end if;
 select count(*) into prior_doc_count from public.onexa_business_documents;
 begin
 perform public.onexa_prepare_inventory_adjustment_handoff(replacement_proposal_id);
 raise exception 'G65_FALLBACK_WORKFLOW_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_DEDICATED_WORKFLOW_REQUIRED' then raise; end if; end;
 insert into public.onexa_approval_workflows(tenant_id,process_key,name_ar,created_by,updated_by)
 values('tenant-smoke-A','inventory_adjustment','Adjustment review',reviewer,reviewer) returning id into wf_id;
 insert into public.onexa_approval_workflow_steps(tenant_id,workflow_id,step_order,name_ar,action_key,assignee_kind,assignee_user_id)
 values('tenant-smoke-A',wf_id,1,'Review','review','user','a0000000-0000-4000-8000-000000000013'),
 ('tenant-smoke-A',wf_id,2,'Approve','approve','user','a0000000-0000-4000-8000-000000000014'),
 ('tenant-smoke-A',wf_id,3,'Post','post','user','a0000000-0000-4000-8000-000000000015');
 begin
 update public.onexa_approval_workflow_steps set assignee_user_id=reviewer where workflow_id=wf_id and action_key='post';
 begin
 perform public.onexa_prepare_inventory_adjustment_handoff(replacement_proposal_id);
 raise exception 'G65_UNSAFE_WORKFLOW_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_WORKFLOW_UNSAFE' then raise; end if; end;
 raise exception 'G65_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_FIXTURE' then raise; end if; end;
 handoff_id:=public.onexa_prepare_inventory_adjustment_handoff(replacement_proposal_id);
 if public.onexa_prepare_inventory_adjustment_handoff(replacement_proposal_id) is distinct from handoff_id
 or not exists(select 1 from public.onexa_inventory_adjustment_handoffs where id=handoff_id and workflow_id=wf_id
 and source_envelope->>'document_type'='inventory_adjustment' and source_envelope->'posting_authorized'='false'::jsonb
 and source_envelope->'business_document_created'='false'::jsonb and (source_envelope->>'gross_total')::numeric=10
 and source_envelope->'journal_lines'=simulation->'journal_lines')
 or (select count(*) from public.onexa_business_documents)<>prior_doc_count
 or (select count(*) from public.onexa_journal_headers)<>prior_journal_count
 then raise exception 'G65_HANDOFF_INVALID_OR_MUTATED_LEDGER'; end if;
 begin
 update public.onexa_approval_workflows set version=2 where id=wf_id;
 begin
 perform public.onexa_prepare_inventory_adjustment_handoff(replacement_proposal_id);
 raise exception 'G65_CHANGED_WORKFLOW_HANDOFF_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_HANDOFF_CHANGED' then raise; end if; end;
 raise exception 'G65_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_FIXTURE' then raise; end if; end;
 if has_table_privilege('authenticated','public.onexa_inventory_adjustment_handoffs','INSERT')
 or has_table_privilege('authenticated','public.onexa_inventory_adjustment_handoffs','UPDATE')
 or has_table_privilege('authenticated','public.onexa_inventory_adjustment_handoffs','DELETE') then raise exception 'G65_HANDOFF_DIRECT_WRITE_ALLOWED'; end if;
 adjustment_doc:=public.onexa_create_inventory_adjustment_draft(replacement_proposal_id);
 if public.onexa_create_inventory_adjustment_draft(replacement_proposal_id) is distinct from adjustment_doc
 or (select count(*) from public.onexa_business_documents)<>prior_doc_count+1
 or not exists(select 1 from public.onexa_business_documents d join public.onexa_business_document_lines l on l.document_id=d.id
 where d.id=adjustment_doc and d.document_type='inventory_adjustment' and d.status='draft' and d.gross_total=10
 and l.quantity=1 and l.net_amount=10 and d.posted_journal_id is null)
 or (select count(*) from public.onexa_journal_headers)<>prior_journal_count
 then raise exception 'G65_PROTECTED_DRAFT_INVALID'; end if;
 -- Exercise actual Gate63, not a fake approval status setter. A configured
 -- workflow alone must not bypass the dedicated protected draft guard.
 begin
 perform public.onexa_transition_business_document(adjustment_doc,'submitted','generic path');
 raise exception 'G65_GATE63_GENERIC_SUBMISSION_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_DRAFT_IMMUTABLE' then raise; end if; end;
 if exists(select 1 from public.onexa_approval_instances where document_id=adjustment_doc)
 or exists(select 1 from public.onexa_approval_decisions where document_id=adjustment_doc)
 or not exists(select 1 from public.onexa_business_documents where id=adjustment_doc and status='draft')
 then raise exception 'G65_GATE63_PARTIAL_APPROVAL_CREATED'; end if;
 -- Positive control: actual runtime executes an ordinary inventory workflow.
 -- Roll back all control records; no stock posting in this test.
 begin
 insert into public.onexa_approval_workflows(tenant_id,process_key,name_ar,created_by,updated_by)
 values('tenant-smoke-A','inventory_issue','Control inventory approval',reviewer,reviewer) returning id into control_wf;
 insert into public.onexa_approval_workflow_steps(tenant_id,workflow_id,step_order,name_ar,action_key,assignee_kind,assignee_user_id)
 select tenant_id,control_wf,step_order,name_ar,action_key,assignee_kind,assignee_user_id
 from public.onexa_approval_workflow_steps where workflow_id=wf_id;
 control_doc:=gen_random_uuid();
 insert into public.onexa_business_documents(id,tenant_id,legal_entity_id,branch_id,module_key,document_type,status,created_by,document_number)
 values(control_doc,'tenant-smoke-A',e,b,'inventory','inventory_issue','draft',reviewer,'CONTROL-G63');
 if public.onexa_transition_business_document(control_doc,'submitted','control') is distinct from 'submitted'
 then raise exception 'G65_GATE63_CONTROL_SUBMIT_FAILED'; end if;
 select id into strict control_instance from public.onexa_approval_instances where document_id=control_doc and status='active';
 begin
 perform public.onexa_transition_business_document(control_doc,'approved','wrong actor');
 raise exception 'G65_GATE63_WRONG_ACTOR_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_APPROVAL_STEP_NOT_ASSIGNED_TO_ACTOR' then raise; end if; end;
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000013',true);
 if public.onexa_transition_business_document(control_doc,'approved','review') is distinct from 'submitted'
 then raise exception 'G65_GATE63_CONTROL_REVIEW_FAILED'; end if;
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000014',true);
 -- Keep volatile transition execution separate from subsequent evidence reads:
 -- SQL subqueries inside the same expression may use the earlier snapshot.
 if public.onexa_transition_business_document(control_doc,'approved','approve') is distinct from 'approved'
 then raise exception 'G65_GATE63_CONTROL_APPROVAL_STATUS_FAILED'; end if;
 if not exists(select 1 from public.onexa_approval_instances i join public.onexa_approval_workflow_steps s on s.id=i.current_step_id
 where i.id=control_instance and i.status='awaiting_post' and s.action_key='post')
 then raise exception 'G65_GATE63_CONTROL_POST_STEP_FAILED'; end if;
 if (select count(*) from public.onexa_approval_decisions where instance_id=control_instance and decision='approved')<>2
 then raise exception 'G65_GATE63_CONTROL_DECISION_COUNT_FAILED'; end if;
 raise exception 'G65_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_FIXTURE' then raise; end if; end;
 perform set_config('test.user_id',reviewer::text,true);
 if (select count(*) from public.onexa_journal_headers)<>prior_journal_count then raise exception 'G65_GATE63_MUTATED_LEDGER'; end if;
 begin
 update public.onexa_business_documents set status='submitted' where id=adjustment_doc;
 raise exception 'G65_DRAFT_GENERIC_SUBMISSION_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_DRAFT_IMMUTABLE' then raise; end if; end;
 begin
 update public.onexa_business_document_lines set quantity=2 where document_id=adjustment_doc;
 raise exception 'G65_DRAFT_LINE_TAMPER_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_DRAFT_IMMUTABLE' then raise; end if; end;
 begin
 insert into public.onexa_business_documents(id,tenant_id,legal_entity_id,branch_id,module_key,document_type,status)
 values(gen_random_uuid(),'tenant-smoke-A',e,b,'inventory','inventory_adjustment','draft');
 raise exception 'G65_UNLINKED_DRAFT_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_HANDOFF_LINK_REQUIRED' then raise; end if; end;
 begin
 perform public.onexa_cancel_reviewed_inventory_adjustment(replacement_proposal_id,'withdraw protected draft');
 if not exists(select 1 from public.onexa_business_documents d join public.onexa_inventory_adjustment_proposals p
 on p.id=replacement_proposal_id where d.id=adjustment_doc and d.status='cancelled'
 and d.cancelled_by=p.cancelled_by and d.cancelled_at=p.cancelled_at)
 then raise exception 'G65_LINKED_DRAFT_CANCEL_FAILED'; end if;
 raise exception 'G65_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_FIXTURE' then raise; end if; end;
 -- The new source type is recognized by the B4 catalog but cannot be
 -- published using the generic B4 API, even with an approved source argument.
 if not exists(select 1 from pg_constraint where conrelid='public.onexa_journal_headers'::regclass
 and conname='onexa_journal_headers_source_document_type_check' and convalidated
 and pg_get_constraintdef(oid,true) like '%inventory_adjustment%')
 then raise exception 'G65_ADJUSTMENT_SOURCE_NOT_RESERVED'; end if;
 begin
 perform public.onexa_post_journal(e,'inventory_adjustment',adjustment_doc::text,1,'approved','{}'::jsonb,
 current_day,current_period,'SAR','forbidden direct adjustment',
 jsonb_build_array(jsonb_build_object('account_code','G65-COST','debit',10,'credit',0),
 jsonb_build_object('account_code','G65-STOCK','debit',0,'credit',10)));
 raise exception 'G65_GL_ONLY_ADJUSTMENT_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_ATOMIC_PUBLISHER_REQUIRED' then raise; end if; end;
 begin
 perform public.onexa_post_journal(e,'inventory_issue',adjustment_doc::text,1,'approved','{}'::jsonb,
 current_day,current_period,'SAR','forbidden source alias',
 jsonb_build_array(jsonb_build_object('account_code','G65-COST','debit',10,'credit',0),
 jsonb_build_object('account_code','G65-STOCK','debit',0,'credit',10)));
 raise exception 'G65_ADJUSTMENT_SOURCE_ALIAS_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_ATOMIC_PUBLISHER_REQUIRED' then raise; end if; end;
 if (select count(*) from public.onexa_journal_headers)<>prior_journal_count
 or exists(select 1 from public.onexa_posting_registry where tenant_id='tenant-smoke-A' and source_document_id=adjustment_doc::text)
 then raise exception 'G65_GL_ONLY_ADJUSTMENT_PARTIAL_WRITE'; end if;
 -- Dedicated submission uses actual Gate63 and the immutable handoff.
 begin
 adjustment_instance:=public.onexa_submit_inventory_adjustment_draft(replacement_proposal_id);
 if adjustment_instance is null then raise exception 'G65_ADJUSTMENT_SUBMISSION_MISSING'; end if;
 if public.onexa_submit_inventory_adjustment_draft(replacement_proposal_id) is distinct from adjustment_instance
 then raise exception 'G65_ADJUSTMENT_SUBMISSION_DUPLICATED'; end if;
 if not exists(select 1 from public.onexa_approval_instances i join public.onexa_inventory_adjustment_handoffs h on h.id=handoff_id
 where i.id=adjustment_instance and i.document_id=adjustment_doc and i.workflow_snapshot=h.workflow_snapshot and i.status='active')
 or not exists(select 1 from public.onexa_business_documents where id=adjustment_doc and status='submitted' and posted_journal_id is null)
 or exists(select 1 from onexa_private.adjustment_submission_permits where document_id=adjustment_doc)
 then raise exception 'G65_ADJUSTMENT_SUBMISSION_RECEIPT_INVALID'; end if;
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000013',true);
 begin
 perform public.onexa_transition_business_document(adjustment_doc,'approved','generic review forbidden');
 raise exception 'G65_GENERIC_ADJUSTMENT_REVIEW_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_APPROVAL_MUTATION_FORBIDDEN' then raise; end if; end;
 if exists(select 1 from public.onexa_approval_decisions where instance_id=adjustment_instance)
 then raise exception 'G65_GENERIC_ADJUSTMENT_PARTIAL_DECISION'; end if;
 select id into strict review_step from public.onexa_approval_workflow_steps where workflow_id=wf_id and action_key='review';
 select id into strict approve_step from public.onexa_approval_workflow_steps where workflow_id=wf_id and action_key='approve';
 begin
 perform public.onexa_approve_inventory_adjustment_step(replacement_proposal_id,approve_step,'out of order');
 raise exception 'G65_OUT_OF_ORDER_APPROVAL_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_STEP_CHANGED' then raise; end if; end;
 -- A named assignment is not sufficient once a required role is revoked.
 begin
 delete from public.fixture_module_grants where tenant_id='tenant-smoke-A'
 and user_id=auth.uid() and module_key='finance' and action='approve';
 begin
 perform public.onexa_approve_inventory_adjustment_step(replacement_proposal_id,review_step,'revoked permission');
 raise exception 'G65_REVOKED_REVIEW_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_STEP_FORBIDDEN' then raise; end if; end;
 if exists(select 1 from public.onexa_approval_decisions where instance_id=adjustment_instance)
 or not exists(select 1 from public.onexa_approval_instances where id=adjustment_instance and current_step_id=review_step and status='active')
 then raise exception 'G65_REVOKED_REVIEW_PARTIAL_WRITE'; end if;
 raise exception 'G65_ROLLBACK_PERMISSION_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_PERMISSION_FIXTURE' then raise; end if; end;
 begin
 update public.onexa_approval_workflows set version=version+1 where id=wf_id;
 begin
 perform public.onexa_approve_inventory_adjustment_step(replacement_proposal_id,review_step,'changed workflow');
 raise exception 'G65_CHANGED_APPROVAL_WORKFLOW_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_WORKFLOW_CHANGED' then raise; end if; end;
 if exists(select 1 from public.onexa_approval_decisions where instance_id=adjustment_instance)
 then raise exception 'G65_CHANGED_WORKFLOW_PARTIAL_DECISION'; end if;
 raise exception 'G65_ROLLBACK_WORKFLOW_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_WORKFLOW_FIXTURE' then raise; end if; end;
 if public.onexa_approve_inventory_adjustment_step(replacement_proposal_id,review_step,'independent review') is distinct from 'submitted'
 then raise exception 'G65_DEDICATED_REVIEW_FAILED'; end if;
 begin
 perform public.onexa_approve_inventory_adjustment_step(replacement_proposal_id,review_step,'replay');
 raise exception 'G65_REPEATED_REVIEW_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_STEP_CHANGED' then raise; end if; end;
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000014',true);
 if public.onexa_approve_inventory_adjustment_step(replacement_proposal_id,approve_step,'independent approval') is distinct from 'approved'
 then raise exception 'G65_DEDICATED_APPROVAL_FAILED'; end if;
 if not exists(select 1 from public.onexa_approval_instances where id=adjustment_instance and status='awaiting_post')
 or (select count(*) from public.onexa_approval_decisions where instance_id=adjustment_instance and decision='approved')<>2
 or not exists(select 1 from public.onexa_business_documents where id=adjustment_doc and status='approved' and posted_journal_id is null)
 then raise exception 'G65_DEDICATED_APPROVAL_RECEIPT_FAILED'; end if;
 perform set_config('test.user_id',reviewer::text,true);
 -- Only the assigned independent poster may prepare the locked contract.
 begin
 perform onexa_private.inventory_adjustment_publish_contract(replacement_proposal_id);
 raise exception 'G65_UNASSIGNED_PUBLISH_CONTRACT_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_PUBLISH_FORBIDDEN' then raise; end if; end;
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000015',true);
 publish_contract:=onexa_private.inventory_adjustment_publish_contract(replacement_proposal_id);
 if publish_contract->>'posting_authorized' is distinct from 'false'
 or publish_contract->>'posted' is distinct from 'false'
 or publish_contract->>'movement_type' is distinct from 'adjustment_out'
 or (publish_contract->>'quantity_delta')::numeric is distinct from -1::numeric
 or (publish_contract->>'value_delta')::numeric is distinct from -10::numeric
 or (publish_contract->>'after_quantity')::numeric is distinct from 5::numeric
 or (publish_contract->>'after_value')::numeric is distinct from 50::numeric
 or jsonb_typeof(publish_contract->'journal_lines'->0->'debit') is distinct from 'number'
 or (select count(*) from public.onexa_journal_headers)<>prior_journal_count
 or exists(select 1 from public.onexa_inventory_movements where source_document_id=adjustment_doc)
 then raise exception 'G65_PUBLISH_CONTRACT_INVALID_OR_MUTATED_LEDGER'; end if;
 if has_function_privilege('authenticated','onexa_private.inventory_adjustment_publish_contract(uuid)','EXECUTE')
 then raise exception 'G65_PUBLISH_CONTRACT_EXPOSED'; end if;
 if to_regprocedure('onexa_private.post_inventory_adjustment_atomic(uuid)') is not null then
 if has_function_privilege('authenticated','onexa_private.post_inventory_adjustment_atomic(uuid)','EXECUTE')
 then raise exception 'G65_PRIVATE_ATOMIC_PUBLISHER_EXPOSED'; end if;
 -- Inject a failure at Gate64's last decision; verify every write rolls back.
 perform set_config('test.adjustment_fault','on',true);
 begin
 perform onexa_private.post_inventory_adjustment_atomic(replacement_proposal_id);
 raise exception 'G65_LATE_FAILURE_NOT_TRIGGERED';
 exception when others then if sqlerrm<>'G65_INJECTED_LATE_POST_FAILURE' then raise; end if; end;
 perform set_config('test.adjustment_fault','off',true);
 if (select count(*) from public.onexa_journal_headers)<>prior_journal_count
 or exists(select 1 from public.onexa_posting_registry where tenant_id='tenant-smoke-A' and source_document_id=adjustment_doc::text)
 or exists(select 1 from public.onexa_inventory_movements where source_document_id=adjustment_doc)
 or exists(select 1 from onexa_private.inventory_adjustment_post_receipts receipt where receipt.proposal_id=replacement_proposal_id)
 or exists(select 1 from onexa_private.adjustment_submission_permits where document_id=adjustment_doc)
 or not exists(select 1 from public.onexa_inventory_balances where item_id=item and quantity_on_hand=6 and inventory_value=60)
 or not exists(select 1 from public.onexa_business_documents where id=adjustment_doc and status='approved' and posted_journal_id is null)
 or not exists(select 1 from public.onexa_approval_instances where id=adjustment_instance and status='awaiting_post')
 or (select count(*) from public.onexa_approval_decisions where instance_id=adjustment_instance)<>2
 then raise exception 'G65_ATOMIC_LATE_FAILURE_PARTIAL_WRITE'; end if;
 begin
 posted_adjustment:=onexa_private.post_inventory_adjustment_atomic(replacement_proposal_id);
 if posted_adjustment is null or (select count(*) from public.onexa_journal_headers)<>prior_journal_count+1
 or not exists(select 1 from public.onexa_inventory_balances where item_id=item and quantity_on_hand=5 and inventory_value=50)
 or not exists(select 1 from public.onexa_inventory_movements where source_document_id=adjustment_doc and journal_id=posted_adjustment
 and quantity_delta=-1 and value_delta=-10 and movement_type='adjustment_out')
 or not exists(select 1 from onexa_private.inventory_adjustment_post_receipts receipt where receipt.proposal_id=replacement_proposal_id and journal_id=posted_adjustment)
 or not exists(select 1 from public.onexa_approval_instances where id=adjustment_instance and status='completed')
 then raise exception 'G65_ATOMIC_POST_INVALID'; end if;
 if onexa_private.post_inventory_adjustment_atomic(replacement_proposal_id) is distinct from posted_adjustment
 then raise exception 'G65_HISTORICAL_REPLAY_FAILED'; end if;
 if (select count(*) from public.onexa_journal_headers)<>prior_journal_count+1
 or (select count(*) from public.onexa_inventory_movements where source_document_id=adjustment_doc)<>1
 or (select count(*) from public.onexa_approval_decisions where instance_id=adjustment_instance)<>3
 then raise exception 'G65_REPLAY_DUPLICATED_WRITES'; end if;
 if to_regprocedure('public.onexa_inventory_adjustment_movement_verified(uuid)') is not null then
 perform set_config('test.user_id',reviewer::text,true);
 if not exists(select 1 from public.onexa_inventory_stock_rollforward where item_id=item
 and diagnostic_status='recorded_movements_agree' and recorded_quantity=5 and recorded_value=50
 and quantity_difference=0 and value_difference=0 and not physical_count_certified)
 then raise exception 'G65_ADJUSTMENT_ROLLFORWARD_NOT_RECONCILED'; end if;
 -- GL-only reversal must remain blocked even for an otherwise valid journal.
 begin
 perform public.onexa_reverse_journal(posted_adjustment,current_day,current_period,'forbidden adjustment reversal');
 raise exception 'G65_ADJUSTMENT_GL_ONLY_REVERSAL_ALLOWED';
 exception when others then
 if sqlerrm not in ('ONEXA_ADJUSTMENT_ATOMIC_PUBLISHER_REQUIRED','ONEXA_INVENTORY_STOCK_COMPENSATION_REQUIRED') then raise; end if;
 end;
 if (select count(*) from public.onexa_journal_headers)<>prior_journal_count+1
 or not exists(select 1 from public.onexa_journal_headers where id=posted_adjustment and state='posted' and reversal_journal_id is null)
 then raise exception 'G65_ADJUSTMENT_REVERSAL_PARTIAL_WRITE'; end if;
 perform set_config('test.tenant_id','tenant-smoke-B',true);
 perform set_config('test.user_id','b0000000-0000-4000-8000-000000000011',true);
 if public.onexa_inventory_adjustment_movement_verified((select receipt.movement_id from onexa_private.inventory_adjustment_post_receipts receipt
 where receipt.proposal_id=replacement_proposal_id)) is distinct from false
 then raise exception 'G65_FOREIGN_ADJUSTMENT_RECEIPT_VISIBLE'; end if;
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000015',true);
 end if;
 -- A balanced but different GL entry must not pass historical verification.
 begin
 update public.onexa_journal_lines set account_code='G65-GRNI' where journal_id=posted_adjustment and line_number=1;
 if to_regprocedure('public.onexa_inventory_adjustment_movement_verified(uuid)') is not null
 and not exists(select 1 from public.onexa_inventory_stock_rollforward where item_id=item
 and diagnostic_status='movement_evidence_invalid' and invalid_movement_count=1)
 then raise exception 'G65_ROLLFORWARD_ACCEPTED_BALANCED_TAMPER'; end if;
 begin
 perform onexa_private.post_inventory_adjustment_atomic(replacement_proposal_id);
 raise exception 'G65_TAMPERED_REPLAY_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_ADJUSTMENT_REPLAY_RECEIPT_INVALID' then raise; end if; end;
 raise exception 'G65_ROLLBACK_TAMPER';
 exception when others then if sqlerrm<>'G65_ROLLBACK_TAMPER' then raise; end if; end;
 -- A later stock event or fiscal close must not invalidate a historical receipt.
 begin
 update public.onexa_inventory_balances set quantity_on_hand=4,inventory_value=40 where item_id=item;
 update public.onexa_fiscal_periods set status='closed' where tenant_id='tenant-smoke-A' and legal_entity_id=e and period_code=current_period;
 if onexa_private.post_inventory_adjustment_atomic(replacement_proposal_id) is distinct from posted_adjustment
 then raise exception 'G65_HISTORICAL_REPLAY_RECALCULATED'; end if;
 if not exists(select 1 from public.onexa_inventory_balances where item_id=item and quantity_on_hand=4 and inventory_value=40)
 then raise exception 'G65_HISTORICAL_REPLAY_CHANGED_LATER_BALANCE'; end if;
 raise exception 'G65_ROLLBACK_LATER_STOCK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_LATER_STOCK_FIXTURE' then raise; end if; end;
 if has_function_privilege('authenticated','onexa_private.verify_inventory_adjustment_post_receipt(uuid)','EXECUTE')
 then raise exception 'G65_REPLAY_VERIFIER_EXPOSED'; end if;
 perform set_config('test.user_id',reviewer::text,true);
 begin
 perform public.onexa_cancel_reviewed_inventory_adjustment(replacement_proposal_id,'cannot cancel posted adjustment');
 raise exception 'G65_POSTED_ADJUSTMENT_CANCEL_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_POSTED_ADJUSTMENT_COMPENSATION_REQUIRED' then raise; end if; end;
 raise exception 'G65_ROLLBACK_POST_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_POST_FIXTURE' then raise; end if; end;
 end if;
 perform set_config('test.user_id',reviewer::text,true);
 perform public.onexa_cancel_reviewed_inventory_adjustment(replacement_proposal_id,'withdraw approved adjustment');
 if not exists(select 1 from public.onexa_approval_instances where id=adjustment_instance and status='cancelled')
 or not exists(select 1 from public.onexa_business_documents where id=adjustment_doc and status='cancelled')
 or (select count(*) from public.onexa_approval_decisions where instance_id=adjustment_instance and decision='approved')<>2
 or (select count(*) from public.onexa_journal_headers)<>prior_journal_count
 or not exists(select 1 from public.onexa_inventory_balances where item_id=item and quantity_on_hand=6 and inventory_value=60)
 then raise exception 'G65_SUBMITTED_ADJUSTMENT_CANCEL_FAILED'; end if;
 -- Exercise the existing private publisher in the opposite direction too.
 -- This excess uses exact SAR whole-halalah value; the earlier 24.6914
 -- simulation remains outside the supported posting precision contract.
 if to_regprocedure('onexa_private.post_inventory_adjustment_atomic(uuid)') is not null then
 perform set_config('test.user_id',reviewer::text,true);
 insert into public.inventory_items(id,tenant_id) values(published_excess_item,'tenant-smoke-A');
 insert into public.inventory_warehouses(id,tenant_id) values(published_excess_wh,'tenant-smoke-A');
 insert into public.onexa_business_documents(id,tenant_id,legal_entity_id,branch_id,document_type,module_key,status,currency,accounting_date,gross_total,subtotal,created_by,dimensions)
 values(published_excess_receipt,'tenant-smoke-A',e,b,'inventory_receipt','inventory','approved','SAR','2026-11-10',60,60,maker,'{}');
 insert into public.onexa_business_document_lines(tenant_id,document_id,item_id,warehouse_id,quantity,unit_price,tax_amount,net_amount,gross_amount)
 values('tenant-smoke-A',published_excess_receipt,published_excess_item,published_excess_wh,6,10,0,60,60);
 published_excess_receipt_journal:=public.onexa_post_inventory_document(published_excess_receipt,'2026-11');
 if published_excess_receipt_journal is null
 or not exists(select 1 from public.onexa_inventory_balances where item_id=published_excess_item and quantity_on_hand=6 and inventory_value=60)
 then raise exception 'G65_PUBLISHED_EXCESS_BASELINE_INVALID'; end if;
 select updated_at into strict published_excess_observed_at from public.onexa_inventory_balances where item_id=published_excess_item;
 published_excess_review_id:=public.onexa_submit_inventory_count_review(e,b,published_excess_wh,published_excess_item,'SAR','8',now(),'published-excess-count','6','60',published_excess_observed_at);
 perform set_config('test.user_id',maker::text,true);
 perform public.onexa_decide_inventory_count_review(published_excess_review_id,'reviewed','independent published excess count');
 perform public.onexa_submit_excess_valuation(published_excess_review_id,'12.50','synthetic invoice','exact SAR excess cost');
 perform set_config('test.user_id',reviewer::text,true);
 perform public.onexa_decide_excess_valuation(published_excess_review_id,'reviewed','independent exact excess valuation');
 perform set_config('test.user_id',maker::text,true);
 published_excess_preview:=public.onexa_preview_inventory_excess_adjustment(published_excess_review_id,current_period,current_day,'G65-GRNI','published excess');
 published_excess_proposal_id:=public.onexa_submit_inventory_adjustment_proposal(published_excess_review_id,current_period,current_day,'G65-GRNI','published excess',published_excess_preview);
 perform set_config('test.user_id',reviewer::text,true);
 perform public.onexa_decide_inventory_adjustment_proposal(published_excess_proposal_id,'reviewed','independent published excess review');
 perform public.onexa_prepare_inventory_adjustment_handoff(published_excess_proposal_id);
 published_excess_doc:=public.onexa_create_inventory_adjustment_draft(published_excess_proposal_id);
 published_excess_instance:=public.onexa_submit_inventory_adjustment_draft(published_excess_proposal_id);
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000013',true);
 if public.onexa_approve_inventory_adjustment_step(published_excess_proposal_id,review_step,'published excess review') is distinct from 'submitted'
 then raise exception 'G65_PUBLISHED_EXCESS_REVIEW_FAILED'; end if;
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000014',true);
 if public.onexa_approve_inventory_adjustment_step(published_excess_proposal_id,approve_step,'published excess approval') is distinct from 'approved'
 then raise exception 'G65_PUBLISHED_EXCESS_APPROVAL_FAILED'; end if;
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000015',true);
 publish_contract:=onexa_private.inventory_adjustment_publish_contract(published_excess_proposal_id);
 if publish_contract->>'movement_type' is distinct from 'adjustment_in'
 or (publish_contract->>'quantity_delta')::numeric is distinct from 2::numeric
 or (publish_contract->>'value_delta')::numeric is distinct from 25::numeric
 or (publish_contract->>'after_quantity')::numeric is distinct from 8::numeric
 or (publish_contract->>'after_value')::numeric is distinct from 85::numeric
 or (select count(*) from public.onexa_journal_headers)<>prior_journal_count+1
 then raise exception 'G65_PUBLISHED_EXCESS_CONTRACT_INVALID'; end if;
 -- A late Gate64 failure must roll back the increase, stock and every receipt.
 perform set_config('test.adjustment_fault','on',true);
 begin
 perform onexa_private.post_inventory_adjustment_atomic(published_excess_proposal_id);
 raise exception 'G65_PUBLISHED_EXCESS_LATE_FAILURE_NOT_TRIGGERED';
 exception when others then if sqlerrm<>'G65_INJECTED_LATE_POST_FAILURE' then raise; end if; end;
 perform set_config('test.adjustment_fault','off',true);
 if (select count(*) from public.onexa_journal_headers)<>prior_journal_count+1
 or exists(select 1 from public.onexa_inventory_movements where source_document_id=published_excess_doc)
 or exists(select 1 from onexa_private.inventory_adjustment_post_receipts receipt where receipt.proposal_id=published_excess_proposal_id)
 or exists(select 1 from public.onexa_posting_registry where tenant_id='tenant-smoke-A' and source_document_id=published_excess_doc::text)
 or not exists(select 1 from public.onexa_inventory_balances where item_id=published_excess_item and quantity_on_hand=6 and inventory_value=60)
 or not exists(select 1 from public.onexa_business_documents where id=published_excess_doc and status='approved' and posted_journal_id is null)
 or not exists(select 1 from public.onexa_approval_instances where id=published_excess_instance and status='awaiting_post')
 then raise exception 'G65_PUBLISHED_EXCESS_LATE_FAILURE_PARTIAL_WRITE'; end if;
 published_excess_posted_journal:=onexa_private.post_inventory_adjustment_atomic(published_excess_proposal_id);
 if published_excess_posted_journal is null or (select count(*) from public.onexa_journal_headers)<>prior_journal_count+2
 or not exists(select 1 from public.onexa_inventory_balances where item_id=published_excess_item and quantity_on_hand=8 and inventory_value=85)
 or not exists(select 1 from public.onexa_inventory_movements where source_document_id=published_excess_doc and journal_id=published_excess_posted_journal
 and movement_type='adjustment_in' and quantity_delta=2 and value_delta=25 and unit_cost=12.5)
 or not exists(select 1 from public.onexa_journal_lines where journal_id=published_excess_posted_journal and line_number=1 and account_code='G65-STOCK' and debit=25 and credit=0)
 or not exists(select 1 from public.onexa_journal_lines where journal_id=published_excess_posted_journal and line_number=2 and account_code='G65-GRNI' and debit=0 and credit=25)
 or not exists(select 1 from public.onexa_posting_registry where tenant_id='tenant-smoke-A' and source_document_type='inventory_adjustment'
 and source_document_id=published_excess_doc::text and journal_id=published_excess_posted_journal)
 or not exists(select 1 from public.onexa_business_documents where id=published_excess_doc and status='posted' and posted_journal_id=published_excess_posted_journal)
 or not exists(select 1 from public.onexa_approval_instances where id=published_excess_instance and status='completed')
 then raise exception 'G65_PUBLISHED_EXCESS_ATOMIC_POST_INVALID'; end if;
 if onexa_private.post_inventory_adjustment_atomic(published_excess_proposal_id) is distinct from published_excess_posted_journal
 or (select count(*) from public.onexa_inventory_movements where source_document_id=published_excess_doc)<>1
 or (select count(*) from public.onexa_approval_decisions where instance_id=published_excess_instance)<>3
 then raise exception 'G65_PUBLISHED_EXCESS_REPLAY_DUPLICATED'; end if;
 perform set_config('test.user_id',reviewer::text,true);
 if not exists(select 1 from public.onexa_inventory_stock_rollforward where item_id=published_excess_item
 and diagnostic_status='recorded_movements_agree' and recorded_quantity=8 and recorded_value=85
 and quantity_difference=0 and value_difference=0 and not physical_count_certified)
 then raise exception 'G65_PUBLISHED_EXCESS_ROLLFORWARD_INVALID'; end if;
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000015',true);
 begin
 perform public.onexa_reverse_journal(published_excess_posted_journal,current_day,current_period,'excess still requires compensation');
 raise exception 'G65_PUBLISHED_EXCESS_GL_ONLY_REVERSAL_ALLOWED';
 exception when others then
 if sqlerrm not in ('ONEXA_ADJUSTMENT_ATOMIC_PUBLISHER_REQUIRED','ONEXA_INVENTORY_STOCK_COMPENSATION_REQUIRED') then raise; end if; end;
 perform set_config('test.user_id',reviewer::text,true);
 begin
 perform public.onexa_cancel_reviewed_inventory_adjustment(published_excess_proposal_id,'posted excess requires compensation');
 raise exception 'G65_PUBLISHED_EXCESS_CANCEL_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_POSTED_ADJUSTMENT_COMPENSATION_REQUIRED' then raise; end if; end;
 end if;
 raise exception 'G65_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_FIXTURE' then raise; end if; end;
 if has_table_privilege('authenticated','onexa_private.adjustment_submission_permits','INSERT')
 or has_table_privilege('authenticated','onexa_private.adjustment_submission_permits','UPDATE')
 or has_table_privilege('authenticated','onexa_private.adjustment_submission_permits','DELETE')
 then raise exception 'G65_SUBMISSION_PERMIT_EXPOSED'; end if;
 if has_table_privilege('authenticated','public.onexa_inventory_adjustment_documents','INSERT')
 or has_table_privilege('authenticated','public.onexa_inventory_adjustment_documents','UPDATE')
 or has_table_privilege('authenticated','public.onexa_inventory_adjustment_documents','DELETE') then raise exception 'G65_DRAFT_LINK_DIRECT_WRITE_ALLOWED'; end if;
 begin
 update public.onexa_inventory_balances set updated_at=observed_at+interval '1 second' where item_id=item;
 begin
 perform public.onexa_inventory_adjustment_posting_precheck(replacement_proposal_id);
 raise exception 'G65_STALE_PROPOSAL_SIMULATED';
 exception when others then if sqlerrm<>'ONEXA_INVENTORY_COUNT_STALE_SNAPSHOT' then raise; end if; end;
 raise exception 'G65_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_FIXTURE' then raise; end if; end;
 perform set_config('test.user_id',maker::text,true);
 if has_table_privilege('authenticated','public.onexa_inventory_adjustment_proposals','INSERT')
 or has_table_privilege('authenticated','public.onexa_inventory_adjustment_proposals','UPDATE')
 or has_table_privilege('authenticated','public.onexa_inventory_adjustment_proposals','DELETE') then
 raise exception 'G65_PROPOSAL_DIRECT_WRITE_ALLOWED'; end if;
 begin
  perform public.onexa_preview_inventory_shortage_adjustment(count_review_id,to_char(now() at time zone 'UTC','YYYY-MM'),(now() at time zone 'UTC')::date,'G65-STOCK','wrong offset');
  raise exception 'G65_WRONG_ADJUSTMENT_ACCOUNT_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_COUNT_ADJUSTMENT_ACCOUNT_INVALID' then raise; end if; end;
 begin
  perform public.onexa_preview_inventory_shortage_adjustment(stale_review_id,to_char(now() at time zone 'UTC','YYYY-MM'),(now() at time zone 'UTC')::date,'G65-COST','unreviewed');
  raise exception 'G65_UNREVIEWED_ADJUSTMENT_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_COUNT_REVIEW_REQUIRED' then raise; end if; end;
 begin
  perform public.onexa_decide_inventory_count_review(count_review_id,'rejected','second decision');
  raise exception 'G65_REPEAT_DECISION_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_COUNT_REVIEW_ALREADY_DECIDED' then raise; end if; end;
 begin
  update public.onexa_inventory_balances set updated_at=observed_at+interval '1 second' where item_id=item;
  begin
   perform public.onexa_decide_inventory_count_review(stale_review_id,'reviewed','stale');
   raise exception 'G65_STALE_REVIEW_ALLOWED';
  exception when others then if sqlerrm<>'ONEXA_INVENTORY_COUNT_STALE_SNAPSHOT' then raise; end if; end;
  raise exception 'G65_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_FIXTURE' then raise; end if; end;
 perform public.onexa_decide_inventory_count_review(stale_review_id,'rejected','requires re-count');
 if not exists(select 1 from public.onexa_inventory_balances where item_id=item and quantity_on_hand=6 and inventory_value=60) then
  raise exception 'G65_REVIEW_MUTATED_STOCK'; end if;
 if has_table_privilege('authenticated','public.onexa_inventory_count_reviews','INSERT')
 or has_table_privilege('authenticated','public.onexa_inventory_count_reviews','UPDATE')
 or has_table_privilege('authenticated','public.onexa_inventory_count_reviews','DELETE') then
  raise exception 'G65_REVIEW_DIRECT_WRITE_EXPOSED'; end if;
 perform set_config('test.user_id',reviewer::text,true);
 begin
  update public.onexa_inventory_balances set inventory_value=61 where item_id=item;
  if not exists(select 1 from public.onexa_inventory_stock_rollforward
    where item_id=item and diagnostic_status='rollforward_difference' and value_difference=1) then
   raise exception 'G65_ROLLFORWARD_VALUE_DIFFERENCE_MISSED'; end if;
  raise exception 'G65_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_FIXTURE' then raise; end if; end;
 begin
  delete from public.onexa_inventory_balances where item_id=item;
  if not exists(select 1 from public.onexa_inventory_stock_rollforward
    where item_id=item and diagnostic_status='balance_missing' and recorded_quantity is null) then
   raise exception 'G65_MISSING_BALANCE_TREATED_AS_ZERO'; end if;
  raise exception 'G65_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_FIXTURE' then raise; end if; end;
 begin
  update public.onexa_inventory_movements set quantity_delta=-3 where source_document_id=iss;
  if not exists(select 1 from public.onexa_inventory_document_reconciliation where document_id=iss and reconciliation_status='movement_line_mismatch') then
   raise exception 'G65_QUANTITY_MISMATCH_ACCEPTED'; end if;
  begin
   perform public.onexa_post_inventory_document(iss,'2026-11');
   raise exception 'G65_CORRUPT_RETRY_ACCEPTED';
  exception when others then if sqlerrm<>'ONEXA_INVENTORY_RECEIPT_INVALID' then raise; end if; end;
  raise exception 'G65_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_FIXTURE' then raise; end if; end;
 begin
  update public.onexa_journal_lines set account_code='G65-STOCK' where journal_id=k and line_number=1;
  if not exists(select 1 from public.onexa_inventory_document_reconciliation where document_id=iss and reconciliation_status='journal_line_mismatch') then
   raise exception 'G65_BALANCED_WRONG_ACCOUNT_ACCEPTED'; end if;
  raise exception 'G65_ROLLBACK_FIXTURE';
 exception when others then if sqlerrm<>'G65_ROLLBACK_FIXTURE' then raise; end if; end;
 begin
  perform public.onexa_reverse_journal(j,'2026-11-12','2026-11','synthetic reversal');
  raise exception 'G65_GL_ONLY_REVERSAL_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_INVENTORY_STOCK_COMPENSATION_REQUIRED' then raise; end if; end;
 perform set_config('test.tenant_id','tenant-smoke-B',true);
 perform set_config('test.user_id','b0000000-0000-4000-8000-000000000011',true);
 if exists(select 1 from public.onexa_inventory_document_reconciliation where document_id in(rec,iss)) then
  raise exception 'G65_FOREIGN_DOCUMENT_VISIBLE'; end if;
end;
$test$;
rollback;
