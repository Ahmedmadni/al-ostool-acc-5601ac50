-- REVIEW ONLY. Materialize one protected Gate34 draft from a reviewed
-- handoff. Deliberately prohibit submission/posting until real Gate63/64
-- integration, dedicated source type and atomic publisher are accepted.
begin;
create table if not exists public.onexa_inventory_adjustment_documents(
 handoff_id uuid primary key references public.onexa_inventory_adjustment_handoffs(id),
 proposal_id uuid not null unique references public.onexa_inventory_adjustment_proposals(id),
 tenant_id text not null,
 document_id uuid not null unique references public.onexa_business_documents(id) deferrable initially deferred,
 line_id uuid not null unique references public.onexa_business_document_lines(id) deferrable initially deferred,
 created_by uuid not null,created_at timestamptz not null default clock_timestamp()
);
alter table public.onexa_inventory_adjustment_documents enable row level security;
drop policy if exists onexa_adjustment_document_link_read on public.onexa_inventory_adjustment_documents;
create policy onexa_adjustment_document_link_read on public.onexa_inventory_adjustment_documents for select to authenticated using(
 tenant_id=onexa_private.claim_tenant_id() and exists(select 1 from public.onexa_inventory_adjustment_handoffs h
 where h.id=handoff_id and h.tenant_id=onexa_inventory_adjustment_documents.tenant_id));
revoke all on public.onexa_inventory_adjustment_documents from public,anon,authenticated;
grant select on public.onexa_inventory_adjustment_documents to authenticated;

-- The private link is reserved within the creation transaction; deferred FKs
-- require both rows by commit. A client cannot fabricate the link or reuse it.
create or replace function onexa_private.guard_adjustment_document_draft()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $guard$
declare _link public.onexa_inventory_adjustment_documents%rowtype; _h public.onexa_inventory_adjustment_handoffs%rowtype;
 _p public.onexa_inventory_adjustment_proposals%rowtype; _e jsonb;
begin
 if tg_op='DELETE' then
 if old.document_type='inventory_adjustment' then raise exception 'ONEXA_ADJUSTMENT_DRAFT_IMMUTABLE'; end if;
 return old;
 end if;
 if tg_op='UPDATE' then
 if old.document_type<>'inventory_adjustment' and new.document_type<>'inventory_adjustment' then return new; end if;
 select * into _link from public.onexa_inventory_adjustment_documents where document_id=old.id;
 select * into _p from public.onexa_inventory_adjustment_proposals where id=_link.proposal_id and tenant_id=_link.tenant_id;
 if old.document_type='inventory_adjustment' and old.status='draft' and new.status='cancelled'
 and _p.cancelled_at is not null and _p.cancelled_by=auth.uid()
 and new.cancelled_by=_p.cancelled_by and new.cancelled_at=_p.cancelled_at
 and (to_jsonb(new)-array['status','cancelled_by','cancelled_at','updated_at'])=
     (to_jsonb(old)-array['status','cancelled_by','cancelled_at','updated_at'])
 then return new; end if;
 raise exception 'ONEXA_ADJUSTMENT_DRAFT_IMMUTABLE';
 end if;
 if new.document_type<>'inventory_adjustment' then return new; end if;
 select * into _link from public.onexa_inventory_adjustment_documents where document_id=new.id and tenant_id=new.tenant_id;
 if not found then raise exception 'ONEXA_ADJUSTMENT_HANDOFF_LINK_REQUIRED'; end if;
 select * into strict _h from public.onexa_inventory_adjustment_handoffs where id=_link.handoff_id and tenant_id=_link.tenant_id;
 _e:=_h.source_envelope;
 if new.status is distinct from 'draft' or new.module_key is distinct from 'inventory'
 or new.origin is distinct from 'native' or new.revision is distinct from 1
 or new.created_by is distinct from _link.created_by or new.created_by is distinct from auth.uid()
 or new.legal_entity_id is distinct from (_e->>'legal_entity_id')::uuid
 or new.branch_id is distinct from (_e->>'branch_id')::uuid
 or new.currency is distinct from _e->>'currency'
 or new.accounting_date is distinct from (_e->>'accounting_date')::date
 or new.document_date is distinct from new.accounting_date
 or new.gross_total is distinct from (_e->>'gross_total')::numeric
 or new.subtotal is distinct from new.gross_total or new.tax_total is distinct from 0::numeric
 or new.discount_total is distinct from 0::numeric
 or new.source_snapshot is distinct from _e||jsonb_build_object('handoff_id',_h.id)
 or new.posted_journal_id is not null then raise exception 'ONEXA_ADJUSTMENT_DRAFT_EVIDENCE_INVALID'; end if;
 return new;
end;
$guard$;
drop trigger if exists onexa_adjustment_document_draft_guard on public.onexa_business_documents;
create trigger onexa_adjustment_document_draft_guard before insert or update or delete on public.onexa_business_documents
for each row execute function onexa_private.guard_adjustment_document_draft();

create or replace function onexa_private.guard_adjustment_document_line()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $guard$
declare _link public.onexa_inventory_adjustment_documents%rowtype; _e jsonb;
begin
 if tg_op in ('UPDATE','DELETE') then
 if exists(select 1 from public.onexa_inventory_adjustment_documents where document_id=old.document_id)
 then raise exception 'ONEXA_ADJUSTMENT_DRAFT_IMMUTABLE'; end if;
 if tg_op='DELETE' then return old; end if;
 end if;
 select * into _link from public.onexa_inventory_adjustment_documents where document_id=new.document_id;
 if not found then return new; end if;
 if tg_op<>'INSERT' then raise exception 'ONEXA_ADJUSTMENT_DRAFT_IMMUTABLE'; end if;
 select source_envelope into strict _e from public.onexa_inventory_adjustment_handoffs where id=_link.handoff_id;
 if new.id is distinct from _link.line_id or new.tenant_id is distinct from _link.tenant_id
 or new.item_id is distinct from (_e->>'item_id')::uuid or new.warehouse_id is distinct from (_e->>'warehouse_id')::uuid
 or new.line_number is distinct from 1 or new.quantity is distinct from abs((_e->>'quantity_delta')::numeric)
 or new.unit_price is distinct from (_e->>'movement_unit_cost')::numeric
 or new.net_amount is distinct from (_e->>'gross_total')::numeric or new.gross_amount is distinct from new.net_amount
 or new.tax_amount is distinct from 0::numeric or new.discount_amount is distinct from 0::numeric
 then raise exception 'ONEXA_ADJUSTMENT_DRAFT_LINE_INVALID'; end if;
 return new;
end;
$guard$;
drop trigger if exists onexa_adjustment_document_line_guard on public.onexa_business_document_lines;
create trigger onexa_adjustment_document_line_guard before insert or update or delete on public.onexa_business_document_lines
for each row execute function onexa_private.guard_adjustment_document_line();

-- Cancellation is atomic with the original proposal release. No generic
-- transition can submit, approve, post, delete or edit this protected draft.
create or replace function onexa_private.cancel_linked_adjustment_draft()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $cancel$
declare _doc uuid; _old_setting text:=coalesce(current_setting('onexa.transition_authorized',true),'');
begin
 select document_id into _doc from public.onexa_inventory_adjustment_documents where proposal_id=new.id and tenant_id=new.tenant_id;
 if not found then return new; end if;
 perform set_config('onexa.transition_authorized','true',true);
 update public.onexa_business_documents set status='cancelled',cancelled_by=new.cancelled_by,cancelled_at=new.cancelled_at
 where id=_doc and tenant_id=new.tenant_id and status='draft';
 if not found then raise exception 'ONEXA_ADJUSTMENT_LINKED_DRAFT_CANCEL_FAILED'; end if;
 perform set_config('onexa.transition_authorized',_old_setting,true);
 return new;
end;
$cancel$;
drop trigger if exists onexa_cancel_linked_adjustment_draft on public.onexa_inventory_adjustment_proposals;
create trigger onexa_cancel_linked_adjustment_draft after update of cancelled_at on public.onexa_inventory_adjustment_proposals
for each row when(old.cancelled_at is null and new.cancelled_at is not null)
execute function onexa_private.cancel_linked_adjustment_draft();

create or replace function public.onexa_create_inventory_adjustment_draft(_proposal_id uuid)
returns uuid language plpgsql security definer set search_path=pg_catalog,public as $create$
declare _actor uuid:=auth.uid(); _tenant text:=onexa_private.claim_tenant_id();
 _hid uuid; _h public.onexa_inventory_adjustment_handoffs%rowtype; _e jsonb;
 _doc uuid:=gen_random_uuid(); _line uuid:=gen_random_uuid(); _existing uuid; _amount numeric(20,4); _dimensions jsonb;
begin
 -- This rechecks both create permissions, uncancelled reviewed status, locks,
 -- exact stock and workflow evidence and same preparer on an existing handoff.
 _hid:=public.onexa_prepare_inventory_adjustment_handoff(_proposal_id);
 select * into strict _h from public.onexa_inventory_adjustment_handoffs where id=_hid and tenant_id=_tenant;
 _e:=_h.source_envelope; _amount:=(_e->>'gross_total')::numeric;
 select document_id into _existing from public.onexa_inventory_adjustment_documents where handoff_id=_hid and tenant_id=_tenant;
 if found then
 if not exists(select 1 from public.onexa_business_documents d join public.onexa_inventory_adjustment_documents l on l.document_id=d.id
 join public.onexa_business_document_lines x on x.id=l.line_id and x.document_id=d.id
 where d.id=_existing and d.tenant_id=_tenant and d.status='draft' and d.posted_journal_id is null
 and d.source_snapshot=_e||jsonb_build_object('handoff_id',_hid) and x.net_amount=_amount and x.gross_amount=_amount)
 then raise exception 'ONEXA_ADJUSTMENT_DRAFT_RECEIPT_INVALID'; end if;
 return _existing;
 end if;
 if not exists(select 1 from public.onexa_legal_entities where id=(_e->>'legal_entity_id')::uuid and tenant_id=_tenant and is_active)
 or not exists(select 1 from public.onexa_branches where id=(_e->>'branch_id')::uuid and tenant_id=_tenant and legal_entity_id=(_e->>'legal_entity_id')::uuid and is_active)
 or not exists(select 1 from public.inventory_items where id=(_e->>'item_id')::uuid and tenant_id=_tenant and is_active)
 or not exists(select 1 from public.inventory_warehouses where id=(_e->>'warehouse_id')::uuid and tenant_id=_tenant and is_active)
 then raise exception 'ONEXA_ADJUSTMENT_DRAFT_MASTER_INVALID'; end if;
 _dimensions:=jsonb_build_object('legalEntity',_e->>'legal_entity_id','branch',_e->>'branch_id','warehouse',_e->>'warehouse_id','item',_e->>'item_id');
 insert into public.onexa_inventory_adjustment_documents(handoff_id,proposal_id,tenant_id,document_id,line_id,created_by)
 values(_hid,_proposal_id,_tenant,_doc,_line,_actor);
 insert into public.onexa_business_documents(id,tenant_id,legal_entity_id,branch_id,module_key,document_type,document_number,
 document_date,accounting_date,status,revision,currency,origin,subtotal,discount_total,tax_total,gross_total,dimensions,source_snapshot,memo,created_by)
 values(_doc,_tenant,(_e->>'legal_entity_id')::uuid,(_e->>'branch_id')::uuid,'inventory','inventory_adjustment','IA-'||_doc::text,
 (_e->>'accounting_date')::date,(_e->>'accounting_date')::date,'draft',1,_e->>'currency','native',_amount,0,0,_amount,
 _dimensions,_e||jsonb_build_object('handoff_id',_hid),_e->>'reason',_actor);
 insert into public.onexa_business_document_lines(id,tenant_id,document_id,line_number,item_id,warehouse_id,description,
 quantity,unit_price,discount_amount,net_amount,tax_amount,gross_amount,dimensions)
 values(_line,_tenant,_doc,1,(_e->>'item_id')::uuid,(_e->>'warehouse_id')::uuid,'Inventory count adjustment (review only)',
 abs((_e->>'quantity_delta')::numeric),(_e->>'movement_unit_cost')::numeric,0,_amount,0,_amount,_dimensions);
 return _doc;
end;
$create$;
revoke all on function onexa_private.guard_adjustment_document_draft() from public,anon,authenticated;
revoke all on function onexa_private.guard_adjustment_document_line() from public,anon,authenticated;
revoke all on function onexa_private.cancel_linked_adjustment_draft() from public,anon,authenticated;
revoke all on function public.onexa_create_inventory_adjustment_draft(uuid) from public,anon,authenticated;
grant execute on function public.onexa_create_inventory_adjustment_draft(uuid) to authenticated;
commit;
