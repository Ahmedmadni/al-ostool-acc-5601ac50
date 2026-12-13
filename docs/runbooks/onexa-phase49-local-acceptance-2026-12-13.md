# Phase 49 — local synthetic acceptance, December 13, 2026

## Verified result

The executable steps from `.github/workflows/onexa-b4-shared-ledger-integrity.yml` ran sequentially against an independent PostgreSQL 17.12 database using synthetic fixtures only. All **72 executable steps passed**. This counts workflow execution steps, not individual assertions, and is not a remote CI result.

The final step executed `scripts/sql-fixtures/gate65-inventory-integrity-smoke.sql` after installing the actual Gate62/63/64 SQL, strict B4 and private atomic adjustment publisher plus receipt-aware rollforward review packages. Two missing publisher signatures remain explicitly fail-closed test doubles; synthetic parent schemas do not establish production compatibility.

Covered cases include atomic adjustment posting and rollback after an injected late approval failure; exact historical replay; recorded stock movement reconciliation; rejection of balanced-but-altered GL evidence; preserving historical receipt validity after later stock events or fiscal closure; and denial of GL-only adjustment reversal. Scope holds and production posting restrictions were not released.

## Report checks

All five existing test commands passed:

- `bun run test:financial-report-integrity`
- `bun run test:b4-report-preview`
- `bun run test:b4-close-diagnostic`
- `bun run test:b4-control-comparison`
- `bun run test:inventory-count-preview`

No observability build entry was available for this resumed run. The required fallback `oj typecheck -b --noEmit` completed successfully.

## Evidence and limitations

The local workflow output ended with `ALL_WORKFLOW_STEPS_PASSED=72` and exit code zero. Temporary execution evidence was read from `/tmp/onexa-dec13-phase49/workflow.log`; temporary files are not durable release evidence.

No connected production data, SQL, grants or feature switches changed during this acceptance run. No actual company journals were created. No signed-in screen acceptance was performed.

Remaining release conditions: independently restored production-like Staging with restore evidence; actual parent-schema and role compatibility; adjustment-specific excess, concurrency and compensating stock/ledger reversal acceptance; physical/opening evidence and accounting cutoff policy; tenant-scoped screen tests; finance/security signoff and separately approved production release. Synthetic success does not authorize activation.