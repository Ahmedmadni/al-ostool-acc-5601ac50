import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { useAuth } from "@/hooks/use-auth";
import { supabase } from "@/integrations/supabase/client";
import { callB4ReadRpc } from "@/lib/accounting/b4-read-rpc";
import { Card } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { exportToExcel } from "@/lib/export";
import { ONEXA_B4_CLOSE_DIAGNOSTIC_ENABLED, ONEXA_B4_CONTROL_COMPARISON_ENABLED } from "@/lib/runtime-flags";
import { B4CloseDiagnostic } from "@/components/accounting/b4-close-diagnostic";
import { B4ControlComparison } from "@/components/accounting/b4-control-comparison";
import { validateB4TrialBalance, summarizeB4Movements, type B4Scope, type B4Category } from "@/lib/accounting/b4-trial-balance";

export function B4TrialBalancePanel() {
  const { user } = useAuth();
  // Remount on principal change to discard the prior scope selection.
  const tenant = typeof user?.app_metadata?.onexa_tenant_id === "string" ? user.app_metadata.onexa_tenant_id.trim() : "";
  return user && tenant ? <Report key={user.id + ":" + tenant} principal={user.id + ":" + tenant} /> : null;
}

function Report({ principal }: { principal: string }) {
  const [entity, setEntity] = useState("");
  const [period, setPeriod] = useState("");
  const [currency, setCurrency] = useState("SAR");
  const [requested, setRequested] = useState<B4Scope | null>(null);
  const entities = useQuery({
    queryKey: ["b4-report-entities",principal],
    queryFn: async () => {
      const {data,error}=await supabase.from("onexa_legal_entities").select("id,name_ar,code,base_currency").order("code");
      if(error) throw error;
      return data ?? [];
    },
  });
  const periods=useQuery({
    queryKey:["b4-report-periods",principal,entity],
    enabled:!!entity,
    queryFn:async()=>{
      const {data,error}=await supabase.from("onexa_fiscal_periods").select("period_code,starts_on,ends_on,status").eq("legal_entity_id",entity).order("starts_on",{ascending:false});
      if(error) throw error;
      return data ?? [];
    },
  });
  const scopeValid=!!entities.data?.some(e=>e.id===entity) && !!periods.data?.some(p=>p.period_code===period) && /^[A-Z]{3}$/.test(currency);
  const active=scopeValid && requested?.legalEntityId===entity && requested?.period===period && requested?.currency===currency;
  const report=useQuery({
    queryKey:["b4-report",principal,requested?.legalEntityId,requested?.period,requested?.currency],
    enabled:!!active,
    retry:false,
    queryFn:async()=>{
      if(!requested) throw new Error("حدد نطاق التقرير.");
      const {data,error}=await callB4ReadRpc("onexa_b4_trial_balance",{
        _legal_entity_id:requested.legalEntityId,_period_code:requested.period,_currency:requested.currency,
      });
      if(error) throw error;
      return validateB4TrialBalance(data,requested);
    },
  });
  const result=active && !report.isFetching && !report.isError ? report.data : undefined;
  const summary=result ? summarizeB4Movements(result) : null;
  const categoryLabels: Record<B4Category,string>={assets:"الأصول",liabilities:"الخصوم",equity:"حقوق الملكية",revenue:"الإيرادات",cost_of_revenue:"تكلفة الإيرادات",operating_expenses:"المصروفات التشغيلية",other_income:"إيرادات أخرى",other_expenses:"مصروفات أخرى"};
  const ready=scopeValid && !entities.isFetching && !periods.isFetching && !entities.isError && !periods.isError;
  return <Card className="p-5 space-y-4" dir="rtl">
    <div><h2 className="font-bold">ميزان المراجعة — الأستاذ العام B4</h2>
      <p className="text-xs text-muted-foreground">معاينة مستقلة للقيود المسجلة فقط؛ لا تتضمن ميزان Excel المستورد ولا تثبت اكتمال الأرصدة الافتتاحية أو ترحيل جميع الموديولات.</p></div>
    <div className="grid gap-3 sm:grid-cols-3">
      <label className="text-sm">الكيان القانوني<select className="block w-full rounded-md border bg-background p-2 mt-1" value={entity} onChange={e=>{
        const id=e.target.value;setEntity(id);setPeriod("");setRequested(null);
        setCurrency(entities.data?.find(a=>a.id===id)?.base_currency ?? "SAR");
      }}><option value="">اختر الكيان</option>{entities.data?.map(e=><option key={e.id} value={e.id}>{e.code} — {e.name_ar}</option>)}</select></label>
      <label className="text-sm">الفترة المالية<select className="block w-full rounded-md border bg-background p-2 mt-1" value={period} disabled={!entity} onChange={e=>{setPeriod(e.target.value);setRequested(null);}}>
        <option value="">اختر الفترة</option>{periods.data?.map(p=><option key={p.period_code} value={p.period_code}>{p.period_code} ({p.status==="closed"?"مغلقة":"مفتوحة"})</option>)}
      </select></label>
      <label className="text-sm">العملة<Input className="mt-1" maxLength={3} value={currency} onChange={e=>{setCurrency(e.target.value.toUpperCase());setRequested(null);}} /></label>
    </div>
    <div className="flex flex-wrap gap-2">
      <Button disabled={!ready || report.isFetching} onClick={()=>{if(active) void report.refetch();else setRequested({legalEntityId:entity,period,currency});}}>عرض / تحديث التقرير</Button>
      <Button variant="outline" disabled={!result || !ready || result.journal_count===0} onClick={()=>{
        if(!result || !ready) return;
        exportToExcel(result.accounts.map(a=>({المصدر:result.source,الكيان:result.legal_entity_id,الفترة:result.period_code,العملة:result.currency,...a})), "B4-trial-balance-"+result.period_code+"-"+result.currency);
      }}>تصدير Excel</Button>
    </div>
    {ONEXA_B4_CLOSE_DIAGNOSTIC_ENABLED && ready && <B4CloseDiagnostic
      key={JSON.stringify([principal,entity,period])} principal={principal} entity={entity} period={period}
    />}
    {(entities.isError || periods.isError || (active && report.isError)) && <p role="alert" className="text-destructive text-sm">تعذر تحميل تقرير الأستاذ العام أو التحقق من صلاحياته وسلامة قيوده. لم يُستبدل ببيانات مستوردة.</p>}
    {(entities.isFetching || periods.isFetching || (active && report.isFetching)) && <p role="status" className="text-sm">جارٍ تحميل البيانات…</p>}
    {result && ready && (result.journal_count===0 ? <p className="text-sm text-muted-foreground">لا توجد قيود مسجلة لهذا النطاق؛ لا يُعد ذلك تأكيدًا لرصيد صفري فعلي.</p> : <>
      <div className="text-sm">{result.journal_count} قيد تراكمي حتى {result.ends_on} — {result.currency} — {result.period_status==="closed"?"فترة مغلقة":"فترة مفتوحة"}</div>
      <div className="overflow-x-auto"><table className="w-full text-sm tabular-nums">
        <thead><tr className="border-b">{["الحساب","التصنيف","افتتاحي","حركة مدين","حركة دائن","ختامي"].map(t=><th className="p-2 text-start" key={t}>{t}</th>)}</tr></thead>
        <tbody>{result.accounts.map(a=><tr className="border-b" key={a.account_code}>{[a.account_code,categoryLabels[a.category],a.opening,a.movement_debit,a.movement_credit,a.closing].map((v,i)=><td className="p-2 whitespace-nowrap" key={i}>{v}</td>)}</tr>)}</tbody>
        <tfoot><tr className="font-bold">{["الإجمالي","",result.opening_net,result.movement_debit,result.movement_credit,result.closing_net].map((v,i)=><td className="p-2" key={i}>{v}</td>)}</tr></tfoot>
      </table></div><p className="text-xs text-muted-foreground">الرصيد الموجب مدين والسالب دائن. الأرقام بالنص العشري الدقيق من قاعدة البيانات.</p>
      {ONEXA_B4_CONTROL_COMPARISON_ENABLED && <B4ControlComparison key={JSON.stringify([principal,result.legal_entity_id,result.period_code,result.currency,report.dataUpdatedAt])} principal={principal} report={result}/>}
      {summary && <div className="space-y-3 border-t pt-4">
        <h3 className="font-bold">معاينة حركات الدخل والمركز المالي</h3>
        <p className="text-xs text-muted-foreground">هذه قراءة للأستاذ العام المسجل وليست قوائم مالية معتمدة. حركة الدخل قد تشمل قيود الإقفال؛ لم يُثبت اكتمال أرصدة الترحيل الافتتاحية أو استبعاد قيود الإقفال من نتيجة الفترة.</p>
        <div className="grid gap-3 md:grid-cols-2">
          <div className="rounded border p-3"><h4 className="font-medium mb-2">حركة حسابات الدخل للفترة</h4>
            {summary.incomeMovements.map(a=><div className="flex justify-between gap-2 text-sm" key={a.category}><span>{categoryLabels[a.category]}</span><span>{a.amount}</span></div>)}
            <div className="border-t mt-2 pt-2 flex justify-between gap-2 font-bold"><span>صافي الحركة</span><span>{summary.periodResult}</span></div>
          </div>
          <div className="rounded border p-3"><h4 className="font-medium mb-2">أرصدة نهاية الفترة</h4>
            {[["الأصول",summary.assets],["الخصوم",summary.liabilities],["حقوق الملكية المسجلة",summary.recordedEquity],["صافي أرصدة الدخل غير المقفلة",summary.cumulativeUnclosedResult],["حقوق الملكية مع أرصدة الدخل",summary.equityIncludingUnclosed],["فرق المطابقة",summary.balanceDifference]].map(([label,value])=><div className="flex justify-between gap-2 text-sm" key={label}><span>{label}</span><span>{value}</span></div>)}
          </div>
        </div>
      </div>}
    </>)}
  </Card>;
}
