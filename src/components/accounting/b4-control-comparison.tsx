import {useState} from "react";
import {useQuery} from "@tanstack/react-query";
import {supabase} from "@/integrations/supabase/client";
import {Button} from "@/components/ui/button";
import {Input} from "@/components/ui/input";
import {exportToExcel} from "@/lib/export";
import {resolveControlAccounts,compareControlBalance} from "@/lib/accounting/b4-control-comparison";
import type {B4TrialBalance} from "@/lib/accounting/b4-trial-balance";

export function B4ControlComparison({principal,report}:{principal:string;report:B4TrialBalance}) {
 const mappings=useQuery({
   queryKey:["b4-control-mappings",principal,report.legal_entity_id],
   retry:false,staleTime:0,gcTime:0,
   queryFn:async()=>{
     const {data,error}=await supabase.from("onexa_account_role_mappings")
       .select("account_role,account_code,is_active").eq("legal_entity_id",report.legal_entity_id)
       .in("account_role",["cash_or_bank","accounts_receivable","accounts_payable","inventory","fixed_asset_cost"]);
     if(error) throw error;
     return data??[];
   },
 });
 const [role,setRole]=useState("");
 const [amount,setAmount]=useState("");
 const [reference,setReference]=useState("");
 const [confirmed,setConfirmed]=useState(false);
 const [error,setError]=useState("");
 const [comparison,setComparison]=useState<{key:string;value:ReturnType<typeof compareControlBalance>}|null>(null);
 const controls=resolveControlAccounts(mappings.data??[],report.accounts);
 const selected=controls.find(c=>c.role===role);
 const ready=mappings.isSuccess&&!mappings.isFetching&&!mappings.isError&&selected?.closing!=null;
 const reset=()=>{setComparison(null);setError("");};
 const comparisonKey=JSON.stringify([selected?.role,selected?.accountCode,selected?.closing,amount,reference,confirmed]);
 const result=ready&&comparison?.key===comparisonKey?comparison.value:null;
 return <section className="border rounded-lg p-4 space-y-3" aria-label="مقارنة الأرصدة الرقابية">
   <h3 className="font-bold">مقارنة الأرصدة الرقابية</h3>
   <p className="text-xs text-muted-foreground">مقارنة يدوية لحساب GL المربوط فقط، وليس مطابقة لجميع البنوك أو الأستاذ المساعد. الرصيد الخارجي لا يُحفظ ولا يُستورد تلقائيًا. تعتمد النتيجة على صحة المستند ونطاقه.</p>
   <p className="text-sm">{report.period_code} — حتى {report.ends_on} — {report.currency}</p>
   {mappings.isFetching&&<p role="status">جارٍ تحميل حسابات الربط…</p>}
   {mappings.isError&&<p role="alert" className="text-destructive">تعذر تحميل حسابات الربط. المقارنة غير متاحة.</p>}
   {mappings.isSuccess&&!mappings.isFetching&&<div className="space-y-3">
     <label className="block text-sm">الحساب الرقابي<select className="block w-full border rounded p-2 bg-background" value={role} onChange={e=>{setRole(e.target.value);setAmount("");setReference("");setConfirmed(false);reset();}}>
       <option value="">اختر الحساب</option>{controls.map(c=><option key={c.role} value={c.role} disabled={c.closing===null}>{c.label} — {c.accountCode??"غير مربوط"} {c.closing===null?"(غير متاح)":""}</option>)}
     </select></label>
     <p className="text-xs text-muted-foreground">الحساب غير المربوط أو غير الظاهر في الأستاذ العام ليس رصيدًا صفريًا مؤكدًا. تكلفة الأصول ليست صافي القيمة الدفترية.</p>
     {selected&&ready&&<>
       <label className="block text-sm">الرصيد الخارجي (الموجب دائن للموردين، ومدين لباقي الحسابات)<Input value={amount} onChange={e=>{setAmount(e.target.value);reset();}} inputMode="decimal" placeholder="0.00"/></label>
       <label className="block text-sm">مرجع المستند الخارجي<Input value={reference} onChange={e=>{setReference(e.target.value);reset();}} placeholder="رقم كشف أو تقرير"/></label>
       <label className="flex gap-2 items-start text-sm"><input type="checkbox" checked={confirmed} onChange={e=>{setConfirmed(e.target.checked);reset();}}/>أؤكد أن الرصيد يخص الكيان والحساب والعملة وتاريخ نهاية الفترة المحددة أعلاه.</label>
       <div className="flex gap-2 flex-wrap">
         <Button disabled={!confirmed||!reference.trim()||!amount.trim()} onClick={()=>{try{setComparison({key:comparisonKey,value:compareControlBalance(selected.role,selected.closing!,amount,reference,confirmed)});setError("");}catch(e){setComparison(null);setError(e instanceof Error?e.message:"تعذرت المقارنة");}}}>احسب الفرق</Button>
         <Button variant="outline" disabled={!result} onClick={()=>{if(result)exportToExcel([{الكيان:report.legal_entity_id,الفترة:report.period_code,حتى:report.ends_on,العملة:report.currency,الحساب:selected.accountCode,المرجع:reference,الأستاذ:result.ledger,الخارجي:result.external,الفرق:result.difference,الحالة:"مقارنة يدوية غير معتمدة"}],"B4-control-comparison-"+report.period_code);}}>تصدير المقارنة</Button>
       </div>
       {error&&<p role="alert" className="text-destructive text-sm">{error}</p>}
       {result&&<div className="grid gap-2 sm:grid-cols-3 text-sm">
         {[[ "رصيد الأستاذ",result.ledger],["الرصيد الخارجي",result.external],["الفرق",result.difference]].map(([label,value])=><div key={label} className="border rounded p-2"><div className="text-muted-foreground">{label}</div><div className="font-bold tabular-nums">{value}</div></div>)}
         <p className="sm:col-span-3">{result.equal?"لا يوجد فرق عددي في الرصيد المدخل؛ لا يعني ذلك اعتماد المطابقة.":"يوجد فرق يحتاج إلى التحقيق والتسوية."}</p>
       </div>}
     </>}
   </div>}
 </section>;
}
