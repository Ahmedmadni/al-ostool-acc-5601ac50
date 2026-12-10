import { useQuery } from "@tanstack/react-query";
import { useState } from "react";
import { callB4ReadRpc } from "@/lib/accounting/b4-read-rpc";
import { Button } from "@/components/ui/button";
import { exportToExcel } from "@/lib/export";
import { CLOSE_BLOCKERS, validateCloseDiagnostic } from "@/lib/accounting/b4-close-diagnostic";

export function B4CloseDiagnostic({principal,entity,period}:{principal:string;entity:string;period:string}) {
  const [requested,setRequested]=useState(false);
  const diagnostic=useQuery({
    queryKey:["b4-close-diagnostic",principal,entity,period],
    enabled:requested,
    retry:false,
    staleTime:0,
    gcTime:0,
    queryFn:async()=>{
      const {data,error}=await callB4ReadRpc("onexa_b4_close_precheck",{_legal_entity_id:entity,_period_code:period});
      if(error) throw error;
      return validateCloseDiagnostic(data,entity,period);
    },
  });
  const result=requested && !diagnostic.isError && !diagnostic.isFetching && diagnostic.isSuccess ? diagnostic.data : undefined;
  return <section className="border rounded-lg p-4 space-y-3" aria-label="الفحص قبل الإقفال المالي">
    <div><h3 className="font-bold">الفحص قبل الإقفال المالي</h3>
      <p className="text-xs text-muted-foreground">تشخيص مستقل لجميع العملات حتى نهاية الفترة، ولا يغير حالة الفترة أو يجيز الإقفال.</p></div>
    <div className="flex gap-2 flex-wrap">
      <Button variant="outline" disabled={diagnostic.isFetching} onClick={()=>{if(requested) void diagnostic.refetch();else setRequested(true);}}>تشغيل / تحديث الفحص</Button>
      <Button variant="outline" disabled={!result} onClick={()=>{
        if(!result) return;
        exportToExcel(CLOSE_BLOCKERS.map(([key,label])=>({
          المصدر:result.source,الكيان:result.legal_entity_id,الفترة:result.period_code,
          بداية_الفترة:result.starts_on,نهاية_الفترة:result.ends_on,حالة_الفترة:result.period_status,
          وقت_جلب_النتيجة:new Date(diagnostic.dataUpdatedAt).toISOString(),
          البند:label,العدد:result[key],العملات:result.currency_count,القيود_المتحقق_منها:result.verified_journal_count,
          مراجعة_يدوية:"مطلوبة",تصريح_الإقفال:"غير متاح",
        })),"B4-close-diagnostic-"+period);
      }}>تصدير الفحص</Button>
    </div>
    {requested && diagnostic.isFetching && <p role="status" className="text-sm">جارٍ فحص القيود والفترات والمستندات…</p>}
    {requested && diagnostic.isError && <p role="alert" className="text-sm text-destructive">تعذر الفحص أو لم تتوفر صلاحية القراءة أو لم يُفعّل الإجراء في قاعدة البيانات. لا توجد نتيجة قابلة للاعتماد.</p>}
    {result && <>
      <div className="text-sm">{result.period_code} — {result.period_status==="closed"?"فترة مغلقة":"فترة مفتوحة"} — {result.currency_count} عملة — {result.verified_journal_count} قيد تراكمي متحقق منه</div>
      <p className="text-xs text-muted-foreground">وقت جلب النتيجة: {new Date(diagnostic.dataUpdatedAt).toLocaleString("ar-SA")}</p>
      <p role="status" className="font-medium text-sm">{result.currency_count===0?"لا توجد قيود مسجلة؛ لا يمكن تأكيد الجاهزية.":result.observed_checks_clear?"لم تظهر عوائق ضمن الفحوص المتاحة؛ المراجعة اليدوية لازمة.":"توجد عوائق في الفحوص المتاحة."}</p>
      <div className="grid gap-2 sm:grid-cols-2">
        {CLOSE_BLOCKERS.map(([key,label])=><div key={key} className="flex justify-between items-center gap-2 border rounded p-2 text-sm">
          <span>{label}</span><span className={result[key]>0?"font-bold text-destructive":"text-muted-foreground"}>{result[key]}</span>
        </div>)}
      </div>
      <div className="text-sm border-t pt-3">
        <h4 className="font-medium">مراجعات خارج نطاق الفحص الآلي</h4>
        <p className="text-muted-foreground text-xs mt-1">مطابقة البنوك والعملاء والموردين والمخزون والأصول والضرائب، اكتمال الأرصدة الافتتاحية والتسويات وقيود القطع والإقفال، واعتماد الصلاحيات ومصادر الترحيل.</p>
        <p className="mt-2 font-medium">لا يمنح هذا التقرير تصريحًا بالإقفال.</p>
      </div>
    </>}
  </section>;
}
