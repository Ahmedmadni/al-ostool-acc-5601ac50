#!/usr/bin/env bash
# Only disposable synthetic PostgreSQL; never use connected customer data.
set -euo pipefail
if [[ "$(psql -XAtc 'select current_database()')" != 'onexa_gate_test' ]] ||
   [[ "$(psql -XAtc "select to_regclass('public.fixture_module_grants') is not null")" != 't' ]]; then
 echo 'ONEXA_ADJUSTMENT_RACE_DISPOSABLE_ONLY' >&2; exit 1
fi
tmp="$(mktemp -d)"
first_pid=''; second_pid=''
cleanup() {
 for pid in "$first_pid" "$second_pid"; do
  if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; fi
 done
 rm -rf "$tmp"
}
trap cleanup EXIT
psql -X -v ON_ERROR_STOP=1 -f scripts/sql-fixtures/onexa-inventory-adjustment-race-setup.sql
for n in 1 2 3; do
 proposal="$(psql -XAtc "select id from public.onexa_inventory_adjustment_proposals where tenant_id='tenant-smoke-A' and reason='ADJUSTMENT-RACE-$n'")"
 [[ "$proposal" =~ ^[0-9a-f-]{36}$ ]] || exit 1
 post="select onexa_private.post_inventory_adjustment_atomic('$proposal'::uuid);"
 cancel="select public.onexa_cancel_reviewed_inventory_adjustment('$proposal'::uuid,'synthetic racing cancellation');"
 first_user='a0000000-0000-4000-8000-000000000015';first_action="$post"
 second_user="$first_user";second_action="$post";expected=''
 if [[ "$n" == 2 ]]; then
  second_user='a0000000-0000-4000-8000-000000000012';second_action="$cancel"
  expected='ONEXA_POSTED_ADJUSTMENT_COMPENSATION_REQUIRED'
 elif [[ "$n" == 3 ]]; then
  first_user='a0000000-0000-4000-8000-000000000012';first_action="$cancel"
  expected='ONEXA_ADJUSTMENT_REVIEW_REQUIRED'
 fi
 cat > "$tmp/first.sql" <<SQL
begin;
set local statement_timeout='15s';
select set_config('test.tenant_id','tenant-smoke-A',true);
select set_config('test.user_id','$first_user',true);
$first_action
select 'ADJUSTMENT_FIRST_OPERATION_COMPLETE';
select pg_sleep(3);
commit;
SQL
 cat > "$tmp/second.sql" <<SQL
begin;
set local statement_timeout='15s';
select set_config('test.tenant_id','tenant-smoke-A',true);
select set_config('test.user_id','$second_user',true);
$second_action
commit;
SQL
 PGAPPNAME="adjustment-first-$n" psql -X -v ON_ERROR_STOP=1 -Atq -f "$tmp/first.sql" > "$tmp/first.log" 2>&1 &
 first_pid=$!
 ready=0
 for _ in $(seq 1 100); do
  if grep -q 'ADJUSTMENT_FIRST_OPERATION_COMPLETE' "$tmp/first.log"; then ready=1;break;fi
  if ! kill -0 "$first_pid" 2>/dev/null; then cat "$tmp/first.log";exit 1;fi
  sleep 0.02
 done
 [[ "$ready" == 1 ]] || { cat "$tmp/first.log";exit 1; }
 PGAPPNAME="adjustment-second-$n" psql -X -v ON_ERROR_STOP=1 -Atq -f "$tmp/second.sql" > "$tmp/second.log" 2>&1 &
 second_pid=$!
 blocked=0
 for _ in $(seq 1 100); do
  if [[ "$(psql -XAtc "select exists(select 1 from pg_stat_activity s where s.application_name='adjustment-second-$n' and exists(select 1 from pg_stat_activity f where f.application_name='adjustment-first-$n' and f.pid=any(pg_blocking_pids(s.pid))))")" == t ]]; then blocked=1;break;fi
  if ! kill -0 "$second_pid" 2>/dev/null; then cat "$tmp/second.log";exit 1;fi
  sleep 0.02
 done
 [[ "$blocked" == 1 ]] || { echo 'ADJUSTMENT_COMPETITOR_DID_NOT_QUEUE';exit 1; }
 wait "$first_pid" || { cat "$tmp/first.log";exit 1; };first_pid=''
 if [[ -z "$expected" ]]; then
  wait "$second_pid" || { cat "$tmp/second.log";exit 1; }
 else
  if wait "$second_pid"; then echo 'ADJUSTMENT_CONFLICT_ALLOWED';exit 1;fi
  grep -q "$expected" "$tmp/second.log" || { cat "$tmp/second.log";exit 1; }
 fi
 second_pid=''
 counts="$(psql -XAt -F '|' -c "
 select
 (select count(*) from onexa_private.inventory_adjustment_post_receipts where proposal_id=p.id),
 (select count(*) from public.onexa_journal_headers where source_document_id=l.document_id::text),
 (select count(*) from public.onexa_inventory_movements where source_document_id=l.document_id),
 (select count(*) from public.onexa_posting_registry where source_document_id=l.document_id::text),
 (select count(*) from public.onexa_approval_decisions where document_id=l.document_id),
 d.status,s.quantity_on_hand,s.inventory_value,p.cancelled_at is not null,
 (select count(*) from onexa_private.adjustment_submission_permits where document_id=l.document_id)
 from public.onexa_inventory_adjustment_proposals p
 join public.onexa_inventory_adjustment_documents l on l.proposal_id=p.id
 join public.onexa_business_documents d on d.id=l.document_id
 join public.onexa_inventory_balances s on s.tenant_id=p.tenant_id and s.item_id=p.item_id and s.warehouse_id=p.warehouse_id
 where p.id='$proposal'::uuid")"
 if [[ "$n" == 3 ]]; then want='0|0|0|0|2|cancelled|6.000000|60.0000|t|0'
 else want='1|1|1|1|3|posted|5.000000|50.0000|f|0';fi
 [[ "$counts" == "$want" ]] || { echo "ADJUSTMENT_RACE_INVALID_RECEIPT: $counts";exit 1; }
 echo "ADJUSTMENT_RACE_${n}_PASSED: competitor queued; exact final receipts"
done
echo 'ALL_ADJUSTMENT_RACES_PASSED=3'