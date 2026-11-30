# Inventory adjustment posting contract — REVIEW ONLY

## Current blockers

- Existing Gate65 receipt and issue publishers hard-code GRNI/project cost mapping and source types. Reusing them for count adjustment would lose the independently selected offset and valuation evidence.
- The captured B4 header source allowlist (gate58_b4_gl_source_type_REVIEW_ONLY.sql) does not include inventory_adjustment. Do not extend it in production or alias adjustments to ordinary receipts/issues.
- Gate63/64 approval instances bind to business documents, not proposal IDs. A reviewed proposal is not an approval instance.
- Entity-specific scope, local accounting cutoff, zero-value quantity changes, compensation/reversal and independent restored Staging acceptance remain unresolved.

## Required publisher transaction (future)

1. Authorize an active member with correct tenant/entity scope and finance/inventory posting rights; enforce independent approval and posting actors. Lock the proposal row shared with cancellation; reject cancelled or non-reviewed evidence. For retries, verify canonical receipt, not merely a status.
2. Bind a dedicated inventory_adjustment source document and immutable revision to the exact reviewed proposal. Require the configured Gate63 instance and final assigned post step; disallow fallback approval. Verify exact stored scope, actor and valuation evidence.
3. Lock stock, fiscal period, account mappings and COA rows in a documented consistent order; rebuild the original preview under the lock. Require unchanged stock quantity/value/timestamp and exact journal equality. Prevent direct GL-only creation/reversal of this source type.
4. Calculate exact signed stock movement and resulting quantity/value. Insert movement and B4 journal through one transaction, with canonical idempotency key. Verify original mapping, line amounts, dimensions, registry and source receipt before finalization.
5. Finalize document, approval, proposal and movement in the same transaction; only then release scope hold. Any failure rolls all writes back. Rollforward and reconciliation must recognize the new source type.
6. Test retries, cancellation/post races, period closing, stock changes, fault injection after each write, cross-tenant/entity access, missing mapping, rounding and reversal. Do not activate until restored Staging and finance/security acceptance.

The current simulation RPC provides arithmetic evidence only. It writes nothing, does not hold locks beyond the query, and always returns posting_authorized=false.
