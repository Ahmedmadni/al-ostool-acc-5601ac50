-- DISPOSABLE ONLY. Committed synthetic parents for independent-session races.
begin;
do $setup$
declare
 e uuid:='a0000000-0000-4000-8000-000000000001';
 b uuid:='a0000000-0000-4000-8000-000000000002';
 maker uuid:='a0000000-0000-4000-8000-000000000011';
 reviewer uuid:='a0000000-0000-4000-8000-000000000012';
 wf uuid; receipt_wf uuid; receipt_doc uuid; item uuid; wh uuid; review_id uuid; proposal uuid; doc uuid;
 observed timestamptz; preview jsonb; step uuid; n integer;
 period text:=to_char(now() at time zone 'UTC','YYYY-MM');
 day date:=(now() at time zone 'UTC')::date;
begin
 if current_database()<>'onexa_gate_test'
 or to_regclass('public.fixture_module_grants') is null
 or to_regprocedure('onexa_private.post_inventory_adjustment_atomic(uuid)') is null
 then raise exception 'ONEXA_ADJUSTMENT_RACE_DISPOSABLE_ONLY'; end if;
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id',maker::text,true);
 insert into public.chart_of_accounts(tenant_id,code,category,account_type)
 values('tenant-smoke-A','RACE-STOCK','assets','detail'),('tenant-smoke-A','RACE-COST','cost_of_revenue','detail'),
 ('tenant-smoke-A','RACE-GRNI','liabilities','detail');
 insert into public.onexa_account_role_mappings(tenant_id,legal_entity_id,account_role,account_code)
 values('tenant-smoke-A',e,'inventory','RACE-STOCK'),
 ('tenant-smoke-A',e,'goods_received_not_invoiced','RACE-GRNI')
 on conflict(tenant_id,legal_entity_id,account_role) do update set account_code=excluded.account_code,is_active=true;
 insert into public.onexa_fiscal_periods(tenant_id,legal_entity_id,period_code,starts_on,ends_on,status)
 values('tenant-smoke-A',e,period,date_trunc('month',day)::date,
 (date_trunc('month',day)+interval '1 month - 1 day')::date,'open')
 on conflict(tenant_id,legal_entity_id,period_code) do nothing;
 insert into public.onexa_approval_workflows(tenant_id,process_key,name_ar,created_by,updated_by)
 values('tenant-smoke-A','inventory_adjustment','Synthetic race only',maker,maker) returning id into wf;
 insert into public.onexa_approval_workflow_steps(tenant_id,workflow_id,step_order,name_ar,action_key,assignee_kind,assignee_user_id)
 values('tenant-smoke-A',wf,1,'Review','review','user','a0000000-0000-4000-8000-000000000013'),
 ('tenant-smoke-A',wf,2,'Approve','approve','user','a0000000-0000-4000-8000-000000000014'),
 ('tenant-smoke-A',wf,3,'Post','post','user','a0000000-0000-4000-8000-000000000015');
 insert into public.onexa_approval_workflows(tenant_id,process_key,name_ar,created_by,updated_by)
 values('tenant-smoke-A','inventory_receipt','Synthetic race stock provenance',maker,maker) returning id into receipt_wf;
 insert into public.onexa_approval_workflow_steps(tenant_id,workflow_id,step_order,name_ar,action_key,assignee_kind,assignee_user_id)
 select tenant_id,receipt_wf,step_order,name_ar,action_key,assignee_kind,assignee_user_id
 from public.onexa_approval_workflow_steps where workflow_id=wf;
 for n in 1..3 loop
 item:=gen_random_uuid();wh:=gen_random_uuid();
 insert into public.inventory_items(id,tenant_id) values(item,'tenant-smoke-A');
 insert into public.inventory_warehouses(id,tenant_id) values(wh,'tenant-smoke-A');
 perform set_config('test.user_id',maker::text,true);
 receipt_doc:=gen_random_uuid();
 insert into public.onexa_business_documents(id,tenant_id,legal_entity_id,branch_id,document_type,module_key,status,currency,accounting_date,gross_total,subtotal,created_by,document_number)
 values(receipt_doc,'tenant-smoke-A',e,b,'inventory_receipt','inventory','draft','SAR',day,60,60,maker,'RACE-STOCK-'||n);
 insert into public.onexa_business_document_lines(tenant_id,document_id,item_id,warehouse_id,quantity,unit_price,tax_amount,net_amount,gross_amount)
 values('tenant-smoke-A',receipt_doc,item,wh,6,10,0,60,60);
 perform public.onexa_transition_business_document(receipt_doc,'submitted','synthetic stock provenance');
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000013',true);
 perform public.onexa_transition_business_document(receipt_doc,'approved','synthetic stock review');
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000014',true);
 perform public.onexa_transition_business_document(receipt_doc,'approved','synthetic stock approval');
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000015',true);
 perform public.onexa_post_inventory_document(receipt_doc,period);
 select updated_at into strict observed from public.onexa_inventory_balances where item_id=item;
 perform set_config('test.user_id',maker::text,true);
 review_id:=public.onexa_submit_inventory_count_review(e,b,wh,item,'SAR','5',now(),'ADJUSTMENT-RACE-'||n,'6','60',observed);
 perform set_config('test.user_id',reviewer::text,true);
 perform public.onexa_decide_inventory_count_review(review_id,'reviewed','synthetic independent count');
 perform set_config('test.user_id',maker::text,true);
 preview:=public.onexa_preview_inventory_shortage_adjustment(review_id,period,day,'RACE-COST','ADJUSTMENT-RACE-'||n);
 proposal:=public.onexa_submit_inventory_adjustment_proposal(review_id,period,day,'RACE-COST','ADJUSTMENT-RACE-'||n,preview);
 perform set_config('test.user_id',reviewer::text,true);
 perform public.onexa_decide_inventory_adjustment_proposal(proposal,'reviewed','synthetic independent proposal');
 perform set_config('test.user_id',maker::text,true);
 perform public.onexa_prepare_inventory_adjustment_handoff(proposal);
 doc:=public.onexa_create_inventory_adjustment_draft(proposal);
 perform public.onexa_submit_inventory_adjustment_draft(proposal);
 select id into strict step from public.onexa_approval_workflow_steps where workflow_id=wf and action_key='review';
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000013',true);
 perform public.onexa_approve_inventory_adjustment_step(proposal,step,'synthetic review');
 select id into strict step from public.onexa_approval_workflow_steps where workflow_id=wf and action_key='approve';
 perform set_config('test.user_id','a0000000-0000-4000-8000-000000000014',true);
 perform public.onexa_approve_inventory_adjustment_step(proposal,step,'synthetic approval');
 end loop;
end;
$setup$;
commit;