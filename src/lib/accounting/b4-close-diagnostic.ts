export const CLOSE_BLOCKERS = [
  ["invalid_currency_count","عملات بها أخطاء في سلامة القيود"],
  ["pending_business_documents","مستندات أعمال معلقة"],
  ["pending_manual_journals","قيود يدوية معلقة"],
  ["missing_or_wrong_receipts","روابط ترحيل مفقودة أو خاطئة"],
  ["manual_period_mismatches","قيود يدوية خارج الفترة المحددة"],
  ["prior_unclosed_periods","فترات سابقة غير مغلقة"],
  ["overlapping_periods","فترات مالية متداخلة"],
] as const;
type Counter = typeof CLOSE_BLOCKERS[number][0] | "currency_count" | "verified_journal_count";
export type CloseDiagnostic = Record<Counter,number> & {
  source:"B4_CLOSE_DIAGNOSTIC";legal_entity_id:string;period_code:string;
  period_status:"open"|"closed";starts_on:string;ends_on:string;
  observed_checks_clear:boolean;manual_review_required:true;close_authorized:false;
};
export function validateCloseDiagnostic(raw:unknown,entity:string,period:string):CloseDiagnostic {
  const fail=():never=>{throw new Error("تعذر التحقق من نتيجة فحص الإقفال.");};
  if(!raw || typeof raw!=="object" || Array.isArray(raw)) return fail();
  const r=raw as Record<string,unknown>;
  if(r.source!=="B4_CLOSE_DIAGNOSTIC" || r.legal_entity_id!==entity || r.period_code!==period ||
    r.manual_review_required!==true || r.close_authorized!==false ||
    (r.period_status!=="open" && r.period_status!=="closed") ||
    typeof r.starts_on!=="string" || typeof r.ends_on!=="string" ||
    !/^\d{4}-\d{2}-\d{2}$/.test(r.starts_on) || !/^\d{4}-\d{2}-\d{2}$/.test(r.ends_on) ||
    r.starts_on>r.ends_on) return fail();
  const fields:Counter[]=[...CLOSE_BLOCKERS.map(([key])=>key),"currency_count","verified_journal_count"];
  for(const k of fields) if(typeof r[k]!=="number" || !Number.isSafeInteger(r[k]) || (r[k] as number)<0) return fail();
  if((r.invalid_currency_count as number)>(r.currency_count as number) ||
     (r.currency_count===0 && r.verified_journal_count!==0) ||
     (r.currency_count===r.invalid_currency_count && r.verified_journal_count!==0) ||
     ((r.currency_count as number)>(r.invalid_currency_count as number) && r.verified_journal_count===0)) return fail();
  const clear=(r.currency_count as number)>0 && CLOSE_BLOCKERS.every(([key])=>r[key]===0);
  if(r.observed_checks_clear!==clear) return fail();
  return r as unknown as CloseDiagnostic;
}
