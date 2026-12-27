import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import ts from "typescript";

const source = readFileSync("src/lib/personal-note-submission.ts", "utf8");
const compiled = ts.transpileModule(source, {
  compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 },
}).outputText;
const { createPersonalNoteSubmissionGate } = await import(
  "data:text/javascript;base64," + Buffer.from(compiled).toString("base64")
);

const submitOnce = createPersonalNoteSubmissionGate();
let inserts = 0;
let release;
const pending = new Promise((resolve) => { release = resolve; });
const create = async () => { inserts++; await pending; };
const first = submitOnce(create);
await Promise.all([submitOnce(create), submitOnce(create)]);
assert.equal(inserts, 1, "concurrent presses must dispatch exactly one insert");
release();
await first;

await submitOnce(async () => { inserts++; });
assert.equal(inserts, 2, "a later intentional addition must still work");

await assert.rejects(submitOnce(async () => { throw new Error("synthetic failure"); }), /synthetic failure/);
await submitOnce(async () => { inserts++; });
assert.equal(inserts, 3, "a failed request must release the gate for retry");

const independent = createPersonalNoteSubmissionGate();
let independentInserts = 0;
let releaseSecond;
const secondPending = new Promise((resolve) => { releaseSecond = resolve; });
const held = submitOnce(async () => { await secondPending; });
await independent(async () => { independentInserts++; });
assert.equal(independentInserts, 1, "gate must be per form, not global");
releaseSecond();
await held;

const route = readFileSync("src/routes/_authenticated/notes/index.tsx", "utf8");
assert.ok(route.includes("useState(createPersonalNoteSubmissionGate)"));
assert.ok(route.includes("const addNote = () => submitOnce(async () => {"));
assert.ok(route.includes("onClick={addNote} disabled={adding}"));
console.log("Personal notes: concurrent add, later add, error retry, form isolation, and route wiring passed");
