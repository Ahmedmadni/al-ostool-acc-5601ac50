# Gate64 source-only receipt guard — 2026-11-29

The approval trigger now requires the module post permission independently of the publisher and verifies the posted B4 journal's tenant, legal entity, source document, revision, currency, positive equal totals and posted state before completing approval. All seven covered source publishers use document ID and revision for the B4 source. Null permission and assignment results deny rather than allow.

The existing native G42/G64 PostgreSQL smoke adds direct privileged attempts with a missing journal, wrong revision and removed post permission, asserting rollback preserves the original approved document and approval instance. Its B4 fixture is a synthetic hook, not an end-to-end production proof.

No hosted schema or data changes; no feature flag activation. Restored Staging, real B4, all seven publisher UATs and finance/security approvals remain mandatory. This is header identity and balance verification, not a replacement for each publisher's full line and source reconciliation.
