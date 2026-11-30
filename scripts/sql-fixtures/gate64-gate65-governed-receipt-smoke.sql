-- Actual Gate62/63/64 + Gate65 + strict captured B4.
-- All test records are synthetic; rollback includes the posted control.
begin;
do $test$
declare
 e constant uuid:='a0000000-0000-4000-8000-000000000001';
 b constant uuid:='a0000000-0000-4000-8000-000000000002';
 maker constant uuid:='a0000000-0000-4000-8000-000000000011';
 wrong_actor constant uuid:='a0000000-0000-4000-8000-000000000012';
 rev constant uuid:='a0000000-0000-4000-8000-000000000013';
 approver constant uuid:='a0000000-0000-4000-8000-000000000014';
 poster constant uuid:='a0000000-0000-4000-8000-000000000015';
 item uuid:=gen_random_uuid(); wh uuid:=gen_random_uuid(); doc uuid:=gen_random_uuid();
 wf uuid; instance uuid; j uuid; journals_before bigint;
begin
 if current_database()<>'onexa_gate_test' then raise exception 'G64_G65_DISPOSABLE_ONLY'; end if;
 perform set_config('test.tenant_id','tenant-smoke-A',true);
 perform set_config('test.user_id',maker::text,true);
 insert into public.inventory_items(id,tenant_id) values(item,'tenant-smoke-A');
 insert into public.inventory_warehouses(id,tenant_id) values(wh,'tenant-smoke-A');
 insert into public.chart_of_accounts(tenant_id,code,category,account_type)
 values('tenant-smoke-A','G6465-STOCK','assets','detail'),('tenant-smoke-A','G6465-GRNI','liabilities','detail');
 insert into public.onexa_account_role_mappings(tenant_id,legal_entity_id,account_role,account_code)
 values('tenant-smoke-A',e,'inventory','G6465-STOCK'),('tenant-smoke-A',e,'goods_received_not_invoiced','G6465-GRNI')
 on conflict(tenant_id,legal_entity_id,account_role) do update set account_code=excluded.account_code,is_active=true;
 insert into public.onexa_approval_workflows(tenant_id,process_key,name_ar,created_by,updated_by)
 values('tenant-smoke-A','inventory_receipt','Inventory receipt control',maker,maker) returning id into wf;
 insert into public.onexa_approval_workflow_steps(tenant_id,workflow_id,step_order,name_ar,action_key,assignee_kind,assignee_user_id)
 values('tenant-smoke-A',wf,1,'Review','review','user',rev),
 ('tenant-smoke-A',wf,2,'Approve','approve','user',approver),
 ('tenant-smoke-A',wf,3,'Post','post','user',poster);
 insert into public.onexa_business_documents(id,tenant_id,legal_entity_id,branch_id,document_type,module_key,status,currency,accounting_date,gross_total,subtotal,created_by,document_number)
 values(doc,'tenant-smoke-A',e,b,'inventory_receipt','inventory','draft','SAR','2026-11-10',100,100,maker,'G64-G65-CONTROL');
 insert into public.onexa_business_document_lines(tenant_id,document_id,item_id,warehouse_id,quantity,unit_price,tax_amount,net_amount,gross_amount)
 values('tenant-smoke-A',doc,item,wh,10,10,0,100,100);
 if public.onexa_transition_business_document(doc,'submitted','control') is distinct from 'submitted' then raise exception 'G6465_SUBMISSION_FAILED'; end if;
 perform set_config('test.user_id',rev::text,true);
 if public.onexa_transition_business_document(doc,'approved','review') is distinct from 'submitted' then raise exception 'G6465_REVIEW_FAILED'; end if;
 perform set_config('test.user_id',approver::text,true);
 if public.onexa_transition_business_document(doc,'approved','approve') is distinct from 'approved' then raise exception 'G6465_APPROVAL_FAILED'; end if;
 select id into strict instance from public.onexa_approval_instances where document_id=doc and status='awaiting_post';
 select count(*) into journals_before from public.onexa_journal_headers;
 perform set_config('test.user_id',wrong_actor::text,true);
 if public.onexa_can_post_business_document(doc) is distinct from false then raise exception 'G6465_WRONG_ACTOR_READY'; end if;
 begin
 perform public.onexa_post_inventory_document(doc,'2026-11');
 raise exception 'G6465_WRONG_ACTOR_POST_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_POST_STEP_NOT_ASSIGNED_TO_ACTOR' then raise; end if; end;
 if (select count(*) from public.onexa_journal_headers)<>journals_before
 or exists(select 1 from public.onexa_inventory_balances where item_id=item)
 or exists(select 1 from public.onexa_inventory_movements where source_document_id=doc)
 or exists(select 1 from public.onexa_inventory_posting_runs where document_id=doc)
 or exists(select 1 from public.onexa_posting_registry where tenant_id='tenant-smoke-A' and source_document_type='inventory_receipt' and source_document_id=doc::text)
 or not exists(select 1 from public.onexa_business_documents where id=doc and status='approved' and posted_journal_id is null)
 or exists(select 1 from public.onexa_approval_decisions where instance_id=instance and decision='posted')
 or not exists(select 1 from public.onexa_approval_instances where id=instance and status='awaiting_post')
 then raise exception 'G6465_REJECTED_POST_PARTIAL_WRITE'; end if;
 perform set_config('test.user_id',poster::text,true);
 if public.onexa_can_post_business_document(doc) is distinct from true then raise exception 'G6465_ASSIGNED_POSTER_NOT_READY'; end if;
 -- Assignment is insufficient if the actor's posting privilege is withdrawn.
 begin
 delete from public.fixture_module_grants where tenant_id='tenant-smoke-A' and user_id=poster and module_key='inventory' and action='post';
 if public.onexa_can_post_business_document(doc) is distinct from false then raise exception 'G6465_REVOKED_POSTER_READY'; end if;
 begin
 perform public.onexa_post_inventory_document(doc,'2026-11');
 raise exception 'G6465_REVOKED_POSTER_ALLOWED';
 exception when others then if sqlerrm<>'ONEXA_INVENTORY_POST_NOT_AUTHORIZED' then raise; end if; end;
 if (select count(*) from public.onexa_journal_headers)<>journals_before
 or exists(select 1 from public.onexa_inventory_balances where item_id=item)
 or exists(select 1 from public.onexa_inventory_movements where source_document_id=doc)
 or exists(select 1 from public.onexa_posting_registry where tenant_id='tenant-smoke-A' and source_document_id=doc::text)
 or not exists(select 1 from public.onexa_approval_instances where id=instance and status='awaiting_post')
 then raise exception 'G6465_REVOKED_POSTER_PARTIAL_WRITE'; end if;
 raise exception 'G6465_ROLLBACK_PERMISSION_FIXTURE';
 exception when others then if sqlerrm<>'G6465_ROLLBACK_PERMISSION_FIXTURE' then raise; end if; end;
 if public.onexa_can_post_business_document(doc) is distinct from true then raise exception 'G6465_RESTORED_POSTER_NOT_READY'; end if;
 begin
 update public.onexa_business_documents set status='posted',posted_by=poster,posted_journal_id=gen_random_uuid() where id=doc;
 raise exception 'G6465_FAKE_RECEIPT_ACCEPTED';
 exception when others then if sqlerrm<>'ONEXA_GOVERNED_POSTING_RECEIPT_INVALID' then raise; end if; end;
 j:=public.onexa_post_inventory_document(doc,'2026-11');
 if j is null or not exists(select 1 from public.onexa_inventory_balances where item_id=item and quantity_on_hand=10 and inventory_value=100)
 or not exists(select 1 from public.onexa_inventory_document_reconciliation where document_id=doc and reconciliation_status='reconciled')
 or not exists(select 1 from public.onexa_approval_instances where id=instance and status='completed')
 or (select count(*) from public.onexa_approval_decisions where instance_id=instance and decision='posted' and actor_user_id=poster and reason='journal:'||j::text)<>1
 or (select count(*) from public.onexa_journal_headers)<>journals_before+1
 or not exists(select 1 from public.onexa_posting_registry where tenant_id='tenant-smoke-A' and legal_entity_id=e
 and source_document_type='inventory_receipt' and source_document_id=doc::text and source_revision=1 and journal_id=j
 and idempotency_key=concat_ws(':','onexa-posting-v1','tenant-smoke-A',e::text,'inventory_receipt',doc::text,'1'))
 or not exists(select 1 from public.onexa_business_documents where id=doc and status='posted' and posted_journal_id=j and posted_by=poster)
 then raise exception 'G6465_POST_AND_APPROVAL_NOT_ATOMIC'; end if;
 if public.onexa_post_inventory_document(doc,'2026-11') is distinct from j
 or (select count(*) from public.onexa_approval_decisions where instance_id=instance and decision='posted')<>1
 or (select count(*) from public.onexa_inventory_movements where source_document_id=doc)<>1
 or (select count(*) from public.onexa_posting_registry where tenant_id='tenant-smoke-A' and source_document_type='inventory_receipt' and source_document_id=doc::text)<>1
 or not exists(select 1 from public.onexa_inventory_balances where item_id=item and quantity_on_hand=10 and inventory_value=100)
 then raise exception 'G6465_REPLAY_DUPLICATED'; end if;
end;
$test$;
rollback;
