export type B4Scope = { legalEntityId: string; period: string; currency: string };
export const B4_CATEGORIES = ["assets","liabilities","equity","revenue","cost_of_revenue","operating_expenses","other_income","other_expenses"] as const;
export type B4Category = typeof B4_CATEGORIES[number];
export type B4Account = { account_code: string; category: B4Category; opening: string; movement_debit: string; movement_credit: string; closing: string };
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
    if (!B4_CATEGORIES.some(c => c===a.category)) return invalid();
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

function exact(units: bigint): string {
  const negative=units<0n;
  const absolute=negative?-units:units;
  const fraction=(absolute%10000n).toString().padStart(4,"0").replace(/0+$/,"");
  return (negative?"-":"")+(absolute/10000n).toString()+(fraction?"."+fraction:"");
}

/** GL movement preview only: period activity is not certified profit, since
 * closing entries and migrated opening balances have not been separated.
 * Never add current-period result to cumulative unclosed P&L again. */
export function summarizeB4Movements(report: B4TrialBalance) {
  const verified=validateB4TrialBalance(report,{legalEntityId:report.legal_entity_id,period:report.period_code,currency:report.currency});
  if (!verified.journal_count) return null;
  const debitSide=new Set<B4Category>(["assets","cost_of_revenue","operating_expenses","other_expenses"]);
  const incomeCategories=new Set<B4Category>(["revenue","cost_of_revenue","operating_expenses","other_income","other_expenses"]);
  const movement=Object.fromEntries(B4_CATEGORIES.map(c=>[c,0n])) as Record<B4Category,bigint>;
  const closing=Object.fromEntries(B4_CATEGORIES.map(c=>[c,0n])) as Record<B4Category,bigint>;
  for (const a of verified.accounts) {
    const sign=debitSide.has(a.category)?1n:-1n;
    movement[a.category]+=sign*(money(a.movement_debit)-money(a.movement_credit));
    closing[a.category]+=sign*money(a.closing);
  }
  const net=(values:Record<B4Category,bigint>)=>
    values.revenue-values.cost_of_revenue-values.operating_expenses+values.other_income-values.other_expenses;
  const cumulativeResult=net(closing);
  const difference=closing.assets-closing.liabilities-closing.equity-cumulativeResult;
  if (difference!==0n) return invalid();
  return {
    periodResult:exact(net(movement)),
    cumulativeUnclosedResult:exact(cumulativeResult),
    assets:exact(closing.assets), liabilities:exact(closing.liabilities),
    recordedEquity:exact(closing.equity), equityIncludingUnclosed:exact(closing.equity+cumulativeResult),
    balanceDifference:exact(difference),
    incomeMovements:B4_CATEGORIES.filter(c=>incomeCategories.has(c)).map(category=>({category,amount:exact(movement[category])})),
  };
}
