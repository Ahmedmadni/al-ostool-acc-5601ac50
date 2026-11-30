import {useState} from "react";
import {ONEXA_INVENTORY_ADJUSTMENT_PROPOSAL_ENABLED} from "@/lib/runtime-flags";
import {InventoryAdjustmentProposalPanel} from "@/components/inventory/inventory-adjustment-proposal-panel";
import {useQuery,useMutation} from "@tanstack/react-query";
import {supabase} from "@/integrations/supabase/client";
import {Button} from "@/components/ui/button";
import {Input} from "@/components/ui/input";
import {exportToExcel} from "@/lib/export";
import {validateShortageDraft,type CountReview,type ShortageDraftInput,type ShortageDraft} from "@/lib/inventory/inventory-count-preview";
const db=supabase as any;
type Period={period_code:string;starts_on:string;ends_on:string};
export function InventoryShortagePreviewPanel({review,principal,onClose}:{review:CountReview;principal:string;onClose:()=>void}){
 const [input,setInput]=useState<ShortageDraftInput>({period:"",date:"",expense:"",reason:""});
 const [result,setResult]=useState<ShortageDraft|null>(null);
 const [confirmed,setConfirmed]=useState(false);
 const periods=useQuery({queryKey:["inventory-shortage-periods",principal,review.legal_entity_id],retry:false,staleTime:0,gcTime:0,
 queryFn:async():Promise<Period[]>=>{
  const {data,error}=await db.from("onexa_fiscal_periods").select("period_code,starts_on,ends_on").eq("tenant_id",review.tenant_id).eq("legal_entity_id",review.legal_entity_id).eq("status","open").order("starts_on",{ascending:false}).limit(101);
  if(error)throw error;
  if(!Array.isArray(data)||data.length>100)throw new Error("Incomplete period list");
  return data;
 }});
 const account=useQuery({queryKey:["inventory-shortage-expense",principal,review.tenant_id,input.expense.trim()],enabled:!!input.expense.trim(),retry:false,staleTime:0,gcTime:0,
 queryFn:async():Promise<{code:string;name_ar:string}|null>=>{
  const {data,error}=await db.from("chart_of_accounts").select("code,name_ar").eq("tenant_id",review.tenant_id).eq("code",input.expense.trim()).eq("is_active",true).eq("account_type","detail").in("category",["operating_expenses","other_expenses","cost_of_revenue"]).limit(2);
  if(error)throw error;
  return Array.isArray(data)&&data.length===1?data[0]:null;
 }});
 const period=periods.data?.find(p=>p.period_code===input.period);
 const ready=periods.isSuccess&&!periods.isFetching&&!periods.isError&&account.isSuccess&&!account.isFetching&&!account.isError&&account.data?.code===input.expense.trim()&&!!period&&input.date>=period.starts_on&&input.date<=period.ends_on&&!!input.reason.trim()&&confirmed;
 const preview=useMutation({mutationFn:async()=>{
  if(!ready)throw new Error("Invalid input");
  const {data,error}=await db.rpc("onexa_preview_inventory_shortage_adjustment",{_review_id:review.id,_period_code:input.period,_accounting_date:input.date,_expense_account_code:input.expense.trim(),_reason:input.reason.trim()});
  if(error)throw error;
  return validateShortageDraft(data,review,input);
 },onMutate:()=>setResult(null),onSuccess:setResult});
 const change=(key:keyof ShortageDraftInput,value:string)=>{setInput(s=>({...s,[key]:value,...(key==="period"?{date:""}:{})}));setConfirmed(false);setResult(null);preview.reset();};
 const busy=preview.isPending;
 const output=ready&&!busy&&!preview.isError?result:null;
 return <section className="border rounded-md p-4 space-y-3">
  <div className="flex justify-between gap-2"><h4 className="font-bold">مسودة قيد عجز المخزون — {review.reference}</h4><Button variant="ghost" size="sm" onClick={onClose}>إغلاق</Button></div>
  <p className="text-xs text-muted-foreground">معاينة تقديرية فقط؛ ليست قيدًا مرحّلًا أو معتمدًا. لا يجوز استخدام قيد يومية مستقل لتجاوز التسوية المخزنية.</p>
  <div className="grid gap-3 sm:grid-cols-2">
   <label className="text-sm">الفترة المالية<select className="block w-full rounded border bg-background p-2" disabled={busy||periods.isFetching||periods.isError} value={input.period} onChange={e=>change("period",e.target.value)}><option value="">اختر فترة مفتوحة</option>{(periods.data??[]).map(p=><option key={p.period_code} value={p.period_code}>{p.period_code}</option>)}</select></label>
   <label className="text-sm">تاريخ القيد المقترح<Input type="date" min={period?.starts_on} max={period?.ends_on} value={input.date} disabled={busy||!period} onChange={e=>change("date",e.target.value)}/></label>
   <label className="text-sm">رمز حساب مصروف العجز<Input value={input.expense} maxLength={100} disabled={busy} onChange={e=>change("expense",e.target.value)}/>{account.isSuccess&&!account.isFetching&&<span className="text-xs">{account.data?.name_ar??"لا يوجد حساب مصروف مطابق ونشط"}</span>}</label>
   <label className="text-sm">سبب التسوية<Input value={input.reason} maxLength={1000} disabled={busy} onChange={e=>change("reason",e.target.value)}/></label>
  </div>
  {(periods.isError||account.isError)&&<p role="alert" className="text-destructive text-sm">تعذر التحقق من الفترة أو الحساب.</p>}
  <label className="flex items-start gap-2 text-sm"><input type="checkbox" disabled={busy} checked={confirmed} onChange={e=>{setConfirmed(e.target.checked);setResult(null);preview.reset();}}/>أؤكد اختيار الحساب والتاريخ للمراجعة فقط، وأن تحديد تاريخ القطع المحاسبي يحتاج اعتمادًا ماليًا.</label>
  <div className="flex flex-wrap gap-2">
   <Button disabled={!ready||busy} onClick={()=>preview.mutate()}>احتساب القيد المقترح</Button>
   <Button variant="outline" disabled={!output} onClick={()=>{if(output)exportToExcel(output.lines.map(l=>({المحضر:output.reference,الكيان:output.legal_entity_id,الفرع:output.branch_id,المستودع:output.warehouse_id,الصنف:output.item_id,الفترة:output.period_code,التاريخ:output.accounting_date,العملة:output.currency,الحساب:l.account_code,مدين:l.debit,دائن:l.credit,السبب:output.reason,الحالة:"معاينة غير مرحّلة ولا تجيز التسوية"})),"inventory-shortage-preview");}}>تصدير مسودة القيد</Button>
  </div>
  {preview.isPending&&<p role="status">جارٍ التحقق من المحضر والرصيد والفترة…</p>}
  {preview.isError&&<p role="alert" className="text-destructive text-sm">تعذرت المعاينة؛ تحقق من المحضر والرصيد والفترة والحساب والصلاحيات.</p>}
  {output&&<div className="overflow-x-auto space-y-2"><p className="text-sm">كمية العجز: {output.shortage_quantity} — القيمة التقديرية: {output.estimated_amount} {output.currency}</p>
   <table className="w-full text-sm"><thead><tr className="border-b"><th className="text-right p-2">الحساب</th><th className="p-2">مدين</th><th className="p-2">دائن</th></tr></thead><tbody>{output.lines.map(l=><tr className="border-b" key={l.account_code}><td className="p-2">{l.account_code}</td><td className="p-2 text-center">{l.debit}</td><td className="p-2 text-center">{l.credit}</td></tr>)}</tbody></table>
   <p className="text-xs text-muted-foreground">الحسابات تحتاج تأكيد المالية. المعاينة لا تُجيز الترحيل.</p>
   {ONEXA_INVENTORY_ADJUSTMENT_PROPOSAL_ENABLED&&<InventoryAdjustmentProposalPanel review={review} preview={output}/>}</div>}
 </section>;
}
