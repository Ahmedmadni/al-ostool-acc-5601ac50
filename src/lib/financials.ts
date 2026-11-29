// Financial Statements Engine
// Generates Balance Sheet, Income Statement, Cash Flow, Equity statements
// from chart_of_accounts (COA) + trial_balance_entries.

import { supabase } from "@/integrations/supabase/client";

export type CoaRow = {
  id: string;
  code: string;
  name_ar: string;
  name_en: string | null;
  category:
    | "assets"
    | "liabilities"
    | "equity"
    | "revenue"
    | "cost_of_revenue"
    | "operating_expenses"
    | "other_income"
    | "other_expenses";
  account_type: "header" | "detail";
  parent_id: string | null;
  level: number;
  is_active: boolean | null;
  is_current: boolean | null;
};

export type TbRow = {
  id: string;
  period: string;
  account_code: string | null;
  account_name: string | null;
  account_type: string | null;
  debit: number | null;
  credit: number | null;
  balance: number | null;
  account_id: string | null;
};

export type FsLine = {
  id: string;
  code: string;
  name: string;
  level: number;
  category: CoaRow["category"];
  isHeader: boolean;
  amount: number; // signed by natural side
  children: FsLine[];
};

export type FinancialStatement = {
  period: string;
  lines: FsLine[];
  totals: Record<string, number>;
};

const DEBIT_NATURAL: CoaRow["category"][] = [
  "assets",
  "cost_of_revenue",
  "operating_expenses",
  "other_expenses",
];

/** Returns balance with natural sign: positive when normal side. */
export function naturalBalance(category: CoaRow["category"], debit: number, credit: number) {
  return DEBIT_NATURAL.includes(category) ? debit - credit : credit - debit;
}

export async function fetchCoa(): Promise<CoaRow[]> {
  const rows: CoaRow[] = [];
  for (let from = 0; ; from += 500) {
    const { data, error } = await supabase.from("chart_of_accounts").select("*")
      .order("code").order("id").range(from, from + 499);
    if (error) throw error;
    rows.push(...((data ?? []) as unknown as CoaRow[]));
    if ((data?.length ?? 0) < 500) return rows;
  }
}

export async function fetchTrialBalance(period?: string): Promise<TbRow[]> {
  if (!period) return [];
  const rows: TbRow[] = [];
  for (let from = 0; ; from += 500) {
    const { data, error } = await supabase.from("trial_balance_entries").select("*")
      .eq("period", period).order("id").range(from, from + 499);
    if (error) throw error;
    rows.push(...((data ?? []) as unknown as TbRow[]));
    if ((data?.length ?? 0) < 500) return rows;
  }
}

export async function fetchPeriods(): Promise<string[]> {
  const set = new Set<string>();
  for (let from = 0; ; from += 500) {
    const { data, error } = await supabase.from("trial_balance_entries")
      .select("period,id").order("period", { ascending: false }).order("id")
      .range(from, from + 499);
    if (error) throw error;
    (data ?? []).forEach((r: { period: string }) => r.period && set.add(r.period));
    if ((data?.length ?? 0) < 500) return Array.from(set);
  }
}

/** Build a hierarchical tree from COA rows. */
export function buildCoaTree(coa: CoaRow[]): CoaRow[] {
  return coa;
}

/** Resolve each TB row exactly once. An explicit ID must agree with its
 * supplied code; a code-only row must resolve to exactly one detail account.
 * Historical inactive accounts remain reportable.
 */
function indexTb(coa: CoaRow[], tb: TbRow[]) {
  const byId = new Map<string, { debit: number; credit: number }>();
  const accounts = new Map(coa.map(a => [a.id, a]));
  const codes = new Map<string, CoaRow[]>();
  for (const a of coa) codes.set(a.code, [...(codes.get(a.code) ?? []), a]);
  let unresolved = 0;
  for (const r of tb) {
    const candidates = r.account_code ? codes.get(r.account_code) ?? [] : [];
    const a = r.account_id ? accounts.get(r.account_id) : candidates.length === 1 ? candidates[0] : undefined;
    const d = Number(r.debit ?? 0);
    const c = Number(r.credit ?? 0);
    if (!Number.isFinite(d) || !Number.isFinite(c) || d < 0 || c < 0 ||
        !a || a.account_type !== "detail" || (r.account_code && r.account_code !== a.code)) {
      if (d !== 0 || c !== 0) unresolved++;
      continue;
    }
    const cur = byId.get(a.id) ?? { debit: 0, credit: 0 };
    cur.debit += d;
    cur.credit += c;
    byId.set(a.id, cur);
  }
  return { byId, unresolved };
}

export function reportReadiness(coa: CoaRow[], tb: TbRow[], period: string): string | null {
  if (!period || !tb.length) return "لا توجد بيانات ميزان مراجعة للفترة المحددة.";
  if (!coa.length) return "شجرة الحسابات غير متاحة.";
  if (tb.some(r => r.period !== period)) return "توجد بيانات من فترات مختلفة.";
  if (indexTb(coa, tb).unresolved) return "توجد أرصدة غير مربوطة بحسابات تفصيلية صحيحة أو مبالغ غير صالحة.";
  // Imported SAR trial balances: check integer halalas rather than a one-riyal tolerance.
  let debit = 0n, credit = 0n;
  for (const r of tb) {
    for (const [side, value] of [["debit", r.debit ?? 0], ["credit", r.credit ?? 0]] as const) {
      const scaled = Number(value) * 100;
      const rounded = Math.round(scaled);
      if (!Number.isSafeInteger(rounded) || Math.abs(scaled - rounded) > 0.000001 || rounded < 0)
        return "المبالغ المستوردة لا تطابق دقة الهللة.";
      if (side === "debit") debit += BigInt(rounded); else credit += BigInt(rounded);
    }
  }
  if (debit !== credit) return "ميزان المراجعة غير متوازن.";
  return null;
}

export function sumMatchingAccounts(coa: CoaRow[], tb: TbRow[], predicate: (a: CoaRow) => boolean): number {
  const idx = indexTb(coa, tb);
  let total = 0;
  for (const a of coa) {
    if (a.account_type !== "detail" || !predicate(a)) continue;
    const e = idx.byId.get(a.id) ?? { debit: 0, credit: 0 };
    total += naturalBalance(a.category, e.debit, e.credit);
  }
  return total;
}

/** Build statement lines for a set of categories. Aggregates children into headers. */
export function buildStatement(
  coa: CoaRow[],
  tb: TbRow[],
  categories: CoaRow["category"][]
): FsLine[] {
  const idx = indexTb(coa, tb);
  const filtered = coa.filter((a) => categories.includes(a.category));
  const byParent = new Map<string | null, CoaRow[]>();
  for (const a of filtered) {
    const arr = byParent.get(a.parent_id) ?? [];
    arr.push(a);
    byParent.set(a.parent_id, arr);
  }
  const roots = filtered.filter((a) => !a.parent_id || !filtered.some((p) => p.id === a.parent_id));

  function buildNode(a: CoaRow): FsLine {
    const children = (byParent.get(a.id) ?? []).map(buildNode);
    let amount = 0;
    if (a.account_type === "detail") {
      const e = idx.byId.get(a.id) ?? { debit: 0, credit: 0 };
      amount = naturalBalance(a.category, e.debit, e.credit);
    } else {
      amount = children.reduce((s, c) => s + c.amount, 0);
    }
    return {
      id: a.id,
      code: a.code,
      name: a.name_ar || a.name_en || a.code,
      level: a.level,
      category: a.category,
      isHeader: a.account_type === "header",
      amount,
      children,
    };
  }

  return roots.map(buildNode);
}

/** Flatten tree for table display. */
export function flattenLines(lines: FsLine[]): FsLine[] {
  const out: FsLine[] = [];
  function walk(arr: FsLine[]) {
    for (const l of arr) {
      out.push(l);
      if (l.children.length) walk(l.children);
    }
  }
  walk(lines);
  return out;
}

export function sumByCategory(coa: CoaRow[], tb: TbRow[], category: CoaRow["category"]): number {
  const idx = indexTb(coa, tb);
  let total = 0;
  for (const a of coa) {
    if (a.category !== category || a.account_type !== "detail") continue;
    const e = idx.byId.get(a.id) ?? { debit: 0, credit: 0 };
    total += naturalBalance(a.category, e.debit, e.credit);
  }
  return total;
}

/** ============= KPI Engine ============= */
export type Kpi = {
  key: string;
  name: string;
  value: number;
  display: string;
  category: "liquidity" | "profitability" | "leverage" | "efficiency" | "investment";
  benchmark?: { good: number; warn: number; direction: "higher" | "lower" };
  status?: "good" | "warn" | "bad";
};

const fmtPct = (v: number) => (isFinite(v) ? `${(v * 100).toFixed(1)}%` : "—");
const fmtNum = (v: number) => (isFinite(v) ? v.toFixed(2) : "—");
const ratio = (numerator: number, denominator: number) =>
  Number.isFinite(numerator) && Number.isFinite(denominator) && denominator > 0 ? numerator / denominator : NaN;

export function computeKpis(coa: CoaRow[], tb: TbRow[]): Kpi[] {
  const assets = sumByCategory(coa, tb, "assets");
  const liabilities = sumByCategory(coa, tb, "liabilities");
  const equity = sumByCategory(coa, tb, "equity");
  const revenue = sumByCategory(coa, tb, "revenue");
  const cogs = sumByCategory(coa, tb, "cost_of_revenue");
  const opex = sumByCategory(coa, tb, "operating_expenses");
  const otherInc = sumByCategory(coa, tb, "other_income");
  const otherExp = sumByCategory(coa, tb, "other_expenses");
  const grossProfit = revenue - cogs;
  const operatingIncome = grossProfit - opex;
  const netIncome = operatingIncome + otherInc - otherExp;

  const idx = indexTb(coa, tb);
  const findSum = (predicate: (a: CoaRow) => boolean) => {
    let t = 0;
    for (const a of coa) {
      if (!predicate(a) || a.account_type !== "detail") continue;
      const e = idx.byId.get(a.id) ?? { debit: 0, credit: 0 };
      t += naturalBalance(a.category, e.debit, e.credit);
    }
    return t;
  };

  // Current/non-current comes from the account's own is_current classification
  // (chart_of_accounts.is_current) — never from an assumed percentage of the
  // total. If no asset/liability account has been classified yet, the liquidity
  // KPIs below report "insufficient data" instead of a fabricated estimate.
  const classified = (category: CoaRow["category"]) => {
    const relevant = coa.filter(a => a.category === category && a.account_type === "detail");
    return relevant.length > 0 && relevant.every(a => {
      const e = idx.byId.get(a.id);
      return (!e || e.debit === e.credit) || typeof a.is_current === "boolean";
    });
  };
  const hasAssetClassification = classified("assets");
  const hasLiabClassification = classified("liabilities");
  const currentAssets = hasAssetClassification ? findSum((a) => a.category === "assets" && a.is_current === true) : NaN;
  const currentLiab = hasLiabClassification ? findSum((a) => a.category === "liabilities" && a.is_current === true) : NaN;
  const inventory = findSum((a) => a.category === "assets" && /inventory|مخزون/i.test(a.name_ar + (a.name_en ?? "")));
  const cash = findSum((a) => a.category === "assets" && /cash|bank|نقد|بنك|صندوق/i.test(a.name_ar + (a.name_en ?? "")));

  const kpis: Kpi[] = [
    {
      key: "current_ratio",
      name: "نسبة التداول",
      category: "liquidity",
      value: ratio(currentAssets, currentLiab),
      display: fmtNum(ratio(currentAssets, currentLiab)),
      benchmark: { good: 2, warn: 1, direction: "higher" },
    },
    {
      key: "quick_ratio",
      name: "نسبة السيولة السريعة",
      category: "liquidity",
      value: ratio((currentAssets - inventory), currentLiab),
      display: fmtNum(ratio((currentAssets - inventory), currentLiab)),
      benchmark: { good: 1, warn: 0.7, direction: "higher" },
    },
    {
      key: "cash_ratio",
      name: "نسبة النقد",
      category: "liquidity",
      value: ratio(cash, currentLiab),
      display: fmtNum(ratio(cash, currentLiab)),
      benchmark: { good: 0.5, warn: 0.2, direction: "higher" },
    },
    {
      key: "gross_margin",
      name: "هامش الربح الإجمالي",
      category: "profitability",
      value: ratio(grossProfit, revenue),
      display: fmtPct(ratio(grossProfit, revenue)),
      benchmark: { good: 0.3, warn: 0.15, direction: "higher" },
    },
    {
      key: "operating_margin",
      name: "هامش التشغيل",
      category: "profitability",
      value: ratio(operatingIncome, revenue),
      display: fmtPct(ratio(operatingIncome, revenue)),
      benchmark: { good: 0.15, warn: 0.05, direction: "higher" },
    },
    {
      key: "net_margin",
      name: "هامش الربح الصافي",
      category: "profitability",
      value: ratio(netIncome, revenue),
      display: fmtPct(ratio(netIncome, revenue)),
      benchmark: { good: 0.1, warn: 0.03, direction: "higher" },
    },
    {
      key: "roa",
      name: "العائد على الأصول (ROA)",
      category: "profitability",
      value: ratio(netIncome, assets),
      display: fmtPct(ratio(netIncome, assets)),
      benchmark: { good: 0.08, warn: 0.03, direction: "higher" },
    },
    {
      key: "roe",
      name: "العائد على حقوق الملكية (ROE)",
      category: "profitability",
      value: ratio(netIncome, equity),
      display: fmtPct(ratio(netIncome, equity)),
      benchmark: { good: 0.15, warn: 0.05, direction: "higher" },
    },
    {
      key: "debt_to_equity",
      name: "الدين إلى حقوق الملكية",
      category: "leverage",
      value: ratio(liabilities, equity),
      display: fmtNum(ratio(liabilities, equity)),
      benchmark: { good: 1, warn: 2, direction: "lower" },
    },
    {
      key: "debt_to_assets",
      name: "الدين إلى الأصول",
      category: "leverage",
      value: ratio(liabilities, assets),
      display: fmtPct(ratio(liabilities, assets)),
      benchmark: { good: 0.4, warn: 0.6, direction: "lower" },
    },
    {
      key: "equity_ratio",
      name: "نسبة حقوق الملكية",
      category: "leverage",
      value: ratio(equity, assets),
      display: fmtPct(ratio(equity, assets)),
      benchmark: { good: 0.5, warn: 0.3, direction: "higher" },
    },
    {
      key: "asset_turnover",
      name: "معدل دوران الأصول",
      category: "efficiency",
      value: ratio(revenue, assets),
      display: fmtNum(ratio(revenue, assets)),
      benchmark: { good: 1, warn: 0.5, direction: "higher" },
    },
    {
      key: "equity_multiplier",
      name: "مضاعف حقوق الملكية",
      category: "investment",
      value: ratio(assets, equity),
      display: fmtNum(ratio(assets, equity)),
      benchmark: { good: 2, warn: 3.5, direction: "lower" },
    },
    {
      key: "working_capital",
      name: "رأس المال العامل",
      category: "liquidity",
      value: currentAssets - currentLiab,
      display: isFinite(currentAssets - currentLiab)
        ? (currentAssets - currentLiab).toLocaleString("ar-SA-u-nu-latn")
        : "—",
    },
  ];

  // Status evaluation — skipped for KPIs whose value is unavailable (e.g. no
  // current/non-current classification yet) so they show no status pill
  // instead of a misleading "bad" from comparing NaN against a benchmark.
  for (const k of kpis) {
    if (!k.benchmark || !isFinite(k.value)) continue;
    const { good, warn, direction } = k.benchmark;
    if (direction === "higher") {
      k.status = k.value >= good ? "good" : k.value >= warn ? "warn" : "bad";
    } else {
      k.status = k.value <= good ? "good" : k.value <= warn ? "warn" : "bad";
    }
  }
  return kpis;
}

/** Summary totals used by Balance Sheet & Income Statement headers. */
export function statementSummary(coa: CoaRow[], tb: TbRow[]) {
  const assets = sumByCategory(coa, tb, "assets");
  const liabilities = sumByCategory(coa, tb, "liabilities");
  const equity = sumByCategory(coa, tb, "equity");
  const revenue = sumByCategory(coa, tb, "revenue");
  const cogs = sumByCategory(coa, tb, "cost_of_revenue");
  const opex = sumByCategory(coa, tb, "operating_expenses");
  const otherInc = sumByCategory(coa, tb, "other_income");
  const otherExp = sumByCategory(coa, tb, "other_expenses");
  const grossProfit = revenue - cogs;
  const operatingIncome = grossProfit - opex;
  const netIncome = operatingIncome + otherInc - otherExp;
  return {
    assets,
    liabilities,
    equity,
    revenue,
    cogs,
    opex,
    otherInc,
    otherExp,
    grossProfit,
    operatingIncome,
    netIncome,
    balanceCheck: assets - (liabilities + equity + netIncome),
  };
}
