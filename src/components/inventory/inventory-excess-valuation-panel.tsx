import {useState} from "react";
import {ONEXA_INVENTORY_ADJUSTMENT_PROPOSAL_ENABLED} from "@/lib/runtime-flags";
import {InventoryAdjustmentProposalPanel} from "@/components/inventory/inventory-adjustment-proposal-panel";
import {useMutation,useQuery,useQueryClient} from "@tanstack/react-query";
import {supabase} from "@/integrations/supabase/client";
import {Button} from "@/components/ui/button";
import {Input} from "@/components/ui/input";
import {exportToExcel} from "@/lib/export";
import {validateExcessValuation,validateExcessDraft,type CountReview,type ExcessValuation,type ExcessDraft} from "@/lib/inventory/inventory-count-preview";
const db=supabase as any;
export function InventoryExcessValuationPanel({review,principal,userId,canCreate,canDecide,onClose}:{review:CountReview;principal:string;userId:string;canCreate:boolean;canDecide:boolean;onClose:()=>void}){
 const cache=useQueryClient(),key=["excess-valuation",principal,review.id];
 const valuation=useQuery({queryKey:key,staleTime:0,gcTime:0,retry:false,queryFn:async():Promise<ExcessValuation|null>=>{
 const {data,error}=await db.rpc("onexa_get_excess_valuation",{_review_id:review.id});if(error)throw error;return data===null?null:validateExcessValuation(data,review);}});
 const [cost,setCost]=useState(""),[reference,setReference]=useState(""),[basis,setBasis]=useState(""),[note,setNote]=useState("");
 const [decision,setDecision]=useState<"reviewed"|"rejected">("reviewed");
 const submit=useMutation({mutationFn:async()=>{
 const {data,error}=await db.rpc("onexa_submit_excess_valuation",{_review_id:review.id,_unit_cost:cost,_reference:reference.trim(),_basis:basis.trim()});if(error)throw error;if(data!==review.id)throw Error("Invalid response");
 },onSuccess:()=>cache.invalidateQueries({queryKey:key})});
 const decide=useMutation({mutationFn:async()=>{
 const {data,error}=await db.rpc("onexa_decide_excess_valuation",{_review_id:review.id,_decision:decision,_note:note.trim()});if(error)throw error;if(data!==review.id)throw Error("Invalid response");
 },onSuccess:()=>cache.invalidateQueries({queryKey:key})});
 const ready=valuation.isSuccess&&!valuation.isFetching&&!valuation.isError, v=ready?valuation.data:null,busy=submit.isPending||decide.isPending;
 return <section className="border rounded-md p-3 space-y-3">
 <div className="flex justify-between"><b>تقييم زيادة المخزون — {review.reference}</b><Button variant="ghost" size="sm" onClick={onClose}>إغلاق</Button></div>
 <p>كمية الزيادة: {review.evidence.quantity_difference} — العملة: {review.currency}</p>
 <p className="text-xs text-muted-foreground">التقييم مستقل عن مراجعة الجرد. لا تسوية أو ترحيل تلقائي.</p>
 {valuation.isFetching&&<p role="status">جارٍ جلب التقييم…</p>}
 {valuation.isError&&<p role="alert">تعذر التحقق من التقييم.</p>}
 {ready&&!v&&canCreate&&<div className="grid gap-2">
 <label>تكلفة الوحدة من مستند مستقل<Input value={cost} inputMode="decimal" disabled={busy} onChange={e=>setCost(e.target.value)}/></label>
 <label>مرجع مستند التقييم<Input maxLength={200} value={reference} disabled={busy} onChange={e=>setReference(e.target.value)}/></label>
 <label>أساس التقييم وسبب الزيادة<Input maxLength={1000} value={basis} disabled={busy} onChange={e=>setBasis(e.target.value)}/></label>
 <Button disabled={busy||!/^\d{1,14}(\.\d{1,6})?$/.test(cost)||!/[1-9]/.test(cost)||!reference.trim()||!basis.trim()} onClick={()=>submit.mutate()}>إرسال التقييم للمراجعة</Button></div>}
 {ready&&!v&&!canCreate&&<p>لا يوجد تقييم مرئي؛ الإعداد يتطلب صلاحية المالية.</p>}
 {v&&<div className="space-y-2">
 <p>التكلفة: {v.unit_cost} — القيمة: {v.total_value} {review.currency}</p><p>المرجع: {v.valuation_reference} — الأساس: {v.valuation_basis}</p>
 <p>الحالة: {v.status==="reviewed"?"تمت مراجعة التقييم":v.status==="rejected"?"مرفوض":"بانتظار المراجعة"}</p>
 {v.review_note&&<p>ملاحظة المراجعة: {v.review_note}</p>}
 {canDecide&&v.status==="submitted"&&v.submitted_by!==userId&&<div className="grid gap-2"><label>قرار المراجعة<select className="block w-full border rounded p-2 bg-background" value={decision} disabled={busy} onChange={e=>setDecision(e.target.value==="rejected"?"rejected":"reviewed")}><option value="reviewed">تمت المراجعة</option><option value="rejected">رفض</option></select></label><label>الملاحظات<Input value={note} disabled={busy} maxLength={1000} onChange={e=>setNote(e.target.value)}/></label><Button disabled={busy||!note.trim()} onClick={()=>decide.mutate()}>حفظ القرار</Button></div>}
 {v.status==="reviewed"&&canCreate&&<Journal key={v.review_id+v.reviewed_at} review={review} valuation={v}/>}
 </div>}
 {(submit.isError||decide.isError)&&<p role="alert" className="text-destructive">تعذر حفظ العملية؛ تحقق من صلاحياتك والرصيد الحالي، ثم حدّث التقييم.</p>}
 <Button variant="outline" disabled={busy||valuation.isFetching} onClick={()=>{submit.reset();decide.reset();void valuation.refetch();}}>تحديث التقييم</Button>
 </section>;
}
function Journal({review,valuation}:{review:CountReview;valuation:ExcessValuation}){
 const [date,setDate]=useState(""),[period,setPeriod]=useState(""),[offset,setOffset]=useState(""),[reason,setReason]=useState(""),[output,setOutput]=useState<ExcessDraft|null>(null);
 const [confirmed,setConfirmed]=useState(false);
 const preview=useMutation({mutationFn:async()=>{
 const {data,error}=await db.rpc("onexa_preview_inventory_excess_adjustment",{_review_id:review.id,_period_code:period,_accounting_date:date,_offset_account_code:offset.trim(),_reason:reason.trim()});if(error)throw error;
 return validateExcessDraft(data,review,valuation,{period,date,offset,reason});
 },onMutate:()=>setOutput(null),onSuccess:setOutput});
 const clear=()=>{setConfirmed(false);setOutput(null);preview.reset();};
 const busy=preview.isPending;
 return <div className="border-t pt-3 space-y-2">
 <b>معاينة القيد المقترح — غير مرحّل</b>
 <p className="text-xs text-muted-foreground">اختر الحساب المقابل حسب سبب الزيادة؛ لا يُفترض أنها إيراد. الخادم يتحقق من الحساب والفترة المفتوحة.</p>
 <div className="grid gap-2 sm:grid-cols-2">
 <label>الفترة (YYYY-MM)<Input value={period} disabled={busy} onChange={e=>{setPeriod(e.target.value);clear();}}/></label>
 <label>التاريخ<Input type="date" value={date} disabled={busy} onChange={e=>{setDate(e.target.value);clear();}}/></label>
 <label>رمز الحساب الدائن<Input value={offset} disabled={busy} maxLength={100} onChange={e=>{setOffset(e.target.value);clear();}}/></label>
 <label>سبب المعالجة المقترحة<Input value={reason} disabled={busy} maxLength={1000} onChange={e=>{setReason(e.target.value);clear();}}/></label></div>
 <label className="flex gap-2"><input type="checkbox" checked={confirmed} disabled={busy} onChange={e=>{setConfirmed(e.target.checked);setOutput(null);preview.reset();}}/>أقر بأن التصنيف والتاريخ للمراجعة فقط.</label>
 <Button disabled={busy||!confirmed||!/^\d{4}-(0[1-9]|1[0-2])$/.test(period)||!date||!offset.trim()||!reason.trim()} onClick={()=>preview.mutate()}>معاينة القيد</Button>
 {preview.isError&&<p role="alert" className="text-destructive">تعذر التحقق من القيد أو التقييم أو الفترة أو الحساب.</p>}
 {output&&!busy&&!preview.isError&&<div className="space-y-2"><p>القيمة: {output.amount} {output.currency} — تصنيف المقابل: {output.offset_category}</p><table className="w-full text-sm"><thead><tr><th>الحساب</th><th>مدين</th><th>دائن</th></tr></thead><tbody>{output.lines.map(l=><tr key={l.account_code}><td>{l.account_code}</td><td>{l.debit}</td><td>{l.credit}</td></tr>)}</tbody></table>
 <Button variant="outline" onClick={()=>exportToExcel(output.lines.map(l=>({المحضر:output.reference,مرجع_التقييم:output.valuation_reference,الكيان:output.legal_entity_id,الفرع:output.branch_id,المستودع:output.warehouse_id,الصنف:output.item_id,التاريخ:output.accounting_date,الفترة:output.period_code,العملة:output.currency,الحساب:l.account_code,مدين:l.debit,دائن:l.credit,السبب:output.reason,الحالة:"معاينة غير مرحّلة"})),"inventory-excess-preview")}>تصدير المعاينة</Button>
 {ONEXA_INVENTORY_ADJUSTMENT_PROPOSAL_ENABLED&&<InventoryAdjustmentProposalPanel review={review} preview={output}/>}</div>}
 </div>;
}
