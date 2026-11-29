export type B4Scope = { legalEntityId: string; period: string; currency: string };
export type B4Account = { account_code: string; opening: string; movement_debit: string; movement_credit: string; closing: string };
export type B4TrialBalance = {
  source: "B4_GL"; legal_entity_id: string; period_code: string; currency: string;
  starts_on: string; ends_on: string; period_status: string; journal_count: number;
  invalid_journal_count: number; opening_net: string; movement_debit: string; movement_credit: string; closing_net: string;
  accounts: B4Account[];
};

function invalid(): never { throw new Error("تعذر التحقق من سلامة تقرير الأستاذ العام."); }
function object(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) return invalid();
  return value as Record<string, unknown>;
}
// Preserve the database's exact numeric strings, not IEEE-754 amounts.
function money(value: unknown): bigint {
  if (typeof value !== "string" || !/^-?\d+(\.\d{1,4})?$/.test(value)) return invalid();
  const negative = value.startsWith("-");
  const [whole, fraction = ""] = value.replace(/^-/, "").split(".");
  const units = BigInt(whole) * 10000n + BigInt(fraction.padEnd(4, "0"));
  return negative ? -units : units;
}
export function validateB4TrialBalance(raw: unknown, scope: B4Scope): B4TrialBalance {
  const r = object(raw);
  if (r.source !== "B4_GL" || r.legal_entity_id !== scope.legalEntityId ||
      r.period_code !== scope.period || r.currency !== scope.currency ||
      r.invalid_journal_count !== 0 || typeof r.journal_count !== "number" ||
      !Number.isSafeInteger(r.journal_count) || r.journal_count < 0 ||
      typeof r.starts_on !== "string" || typeof r.ends_on !== "string" ||
      !/^\d{4}-\d{2}-\d{2}$/.test(r.starts_on) || !/^\d{4}-\d{2}-\d{2}$/.test(r.ends_on) ||
      r.starts_on > r.ends_on || !["open","closed"].includes(String(r.period_status)) ||
      !Array.isArray(r.accounts)) return invalid();
  const codes = new Set<string>();
  let opening=0n, debit=0n, credit=0n, closing=0n;
  for (const rawAccount of r.accounts) {
    const a = object(rawAccount);
    if (typeof a.account_code !== "string" || !a.account_code.trim() || codes.has(a.account_code)) return invalid();
    codes.add(a.account_code);
    const o=money(a.opening), d=money(a.movement_debit), c=money(a.movement_credit), b=money(a.closing);
    if (d<0n || c<0n || o+d-c!==b) return invalid();
    opening+=o; debit+=d; credit+=c; closing+=b;
  }
  if (opening!==0n || closing!==0n || debit!==credit ||
      opening!==money(r.opening_net) || closing!==money(r.closing_net) ||
      debit!==money(r.movement_debit) || credit!==money(r.movement_credit) ||
      (r.journal_count===0 ? r.accounts.length!==0 : r.accounts.length===0)) return invalid();
  return r as unknown as B4TrialBalance;
}
