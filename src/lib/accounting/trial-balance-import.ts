export type TrialBalanceImportRow = { account_code: string; debit: string; credit: string };

// Import preview only; RPC validates the same data independently.
export function prepareTrialBalanceImport(rows: Record<string, unknown>[]): TrialBalanceImportRow[] {
  if (!rows.length || rows.length > 10000) throw new Error("يجب أن يحتوي الملف على 1 إلى 10000 حساب.");
  const codes = new Set<string>();
  let debit = 0n, credit = 0n;
  const amount = (raw: unknown, row: number) => {
    const text = raw == null || raw === "" ? "0" : String(raw).trim();
    if (!/^[0-9]{1,12}([.][0-9]{1,2})?$/.test(text)) throw new Error(`مبلغ غير صالح في الصف ${row}.`);
    const [whole, fraction = ""] = text.split(".");
    return { text, cents: BigInt(whole) * 100n + BigInt(fraction.padEnd(2, "0")) };
  };
  const payload = rows.map((r, i) => {
    const code = String(r.account_code ?? r["كود الحساب"] ?? "").trim();
    if (!code || codes.has(code)) throw new Error(`كود حساب فارغ أو مكرر في الصف ${i+2}.`);
    codes.add(code);
    const d = amount(r.debit ?? r["مدين"], i+2), c = amount(r.credit ?? r["دائن"], i+2);
    debit += d.cents; credit += c.cents;
    return { account_code: code, debit: d.text, credit: c.text };
  });
  if (debit !== credit) throw new Error("ميزان المراجعة غير متوازن حتى مستوى الهللة.");
  return payload;
}
