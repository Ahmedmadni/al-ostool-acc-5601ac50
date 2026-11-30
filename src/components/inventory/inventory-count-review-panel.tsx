import {useState} from "react";
import {ONEXA_INVENTORY_ADJUSTMENT_PROPOSAL_ENABLED} from "@/lib/runtime-flags";
import {InventoryAdjustmentProposalPanel} from "@/components/inventory/inventory-adjustment-proposal-panel";
import {useMutation,useQuery,useQueryClient} from "@tanstack/react-query";
import {supabase} from "@/integrations/supabase/client";
import {Button} from "@/components/ui/button";
import {ONEXA_INVENTORY_SHORTAGE_PREVIEW_ENABLED} from "@/lib/runtime-flags";
import {InventoryShortagePreviewPanel} from "@/components/inventory/inventory-shortage-preview-panel";
import {ONEXA_INVENTORY_EXCESS_VALUATION_ENABLED} from "@/lib/runtime-flags";
import {InventoryExcessValuationPanel} from "@/components/inventory/inventory-excess-valuation-panel";
import {Input} from "@/components/ui/input";
import {exportToExcel} from "@/lib/export";
import {validateCountReview,type CountScope,type CountPreview,type CountReview} from "@/lib/inventory/inventory-count-preview";
const db=supabase as any;
type Permissions={read:boolean;submit:boolean;decide:boolean;draft?:boolean};
const labels={submitted:"بانتظار المراجعة",reviewed:"تمت المراجعة",rejected:"مرفوض"};
export function InventoryCountReviewPanel({scope,principal,tenant,userId,preview}:{scope:CountScope;principal:string;tenant:string;userId:string;preview:CountPreview|null}){
 const cache=useQueryClient();
 const key=["inventory-count-reviews",principal,scope];
 const perms=useQuery({queryKey:["inventory-count-review-permissions",principal],retry:false,staleTime:0,gcTime:0,
 queryFn:async():Promise<Permissions>=>{
  const {data,error}=await db.rpc("onexa_inventory_count_review_permissions");
  if(error)throw error;
  if(!data||typeof data.read!=="boolean"||typeof data.submit!=="boolean"||typeof data.decide!=="boolean"||(!data.read&&(data.submit||data.decide)))throw new Error("Invalid permissions");
  return data;
 }});
 const allowed=perms.isSuccess&&!perms.isFetching&&!perms.isError&&perms.data.read;
 const rows=useQuery({queryKey:key,enabled:allowed,retry:false,staleTime:0,gcTime:0,
 queryFn:async():Promise<CountReview[]>=>{
  let q=db.from("onexa_inventory_count_reviews").select("id,tenant_id,legal_entity_id,branch_id,warehouse_id,item_id,currency,reference,evidence,status,submitted_by,submitted_at,reviewed_by,reviewed_at,review_note").eq("tenant_id",tenant);
  for(const [k,v] of Object.entries(scope))q=q.eq(k,v);
  const {data,error}=await q.order("submitted_at",{ascending:false}).order("id").limit(101);
  if(error)throw error;
  if(!Array.isArray(data))throw new Error("Invalid list");
  return data.map(r=>validateCountReview(r,scope,tenant));
 }});
 const [selected,setSelected]=useState("");
 const [draftId,setDraftId]=useState("");
 const [proposalReviewId,setProposalReviewId]=useState("");
 const [excessId,setExcessId]=useState("");
 const [note,setNote]=useState("");
 const [decision,setDecision]=useState<"reviewed"|"rejected">("reviewed");
 const [sent,setSent]=useState("");
 const [confirmedKey,setConfirmedKey]=useState("");
 const previewKey=preview?JSON.stringify(preview):"";
 const confirm=!!previewKey&&confirmedKey===previewKey;
 const submit=useMutation({mutationFn:async(p:CountPreview)=>{
  const {data,error}=await db.rpc("onexa_submit_inventory_count_review",{_legal_entity_id:p.legal_entity_id,_branch_id:p.branch_id,_warehouse_id:p.warehouse_id,_item_id:p.item_id,_currency:p.currency,_counted_quantity:p.counted_quantity,_counted_at:p.counted_at,_reference:p.reference,_observed_quantity:p.recorded_quantity,_observed_value:p.recorded_value,_observed_updated_at:p.balance_updated_at});
  if(error)throw error;
  if(typeof data!=="string"||!data)throw new Error("Invalid response");
  return JSON.stringify(p);
 },onSuccess:async(k)=>{setSent(k);setConfirmedKey("");await cache.invalidateQueries({queryKey:key});}});
 const decide=useMutation({mutationFn:async({id,d,n}:{id:string;d:"reviewed"|"rejected";n:string})=>{
  const {data,error}=await db.rpc("onexa_decide_inventory_count_review",{_id:id,_decision:d,_note:n});
  if(error)throw error;
  if(data!==id)throw new Error("Invalid response");
 },onSuccess:async()=>{setSelected("");setNote("");await cache.invalidateQueries({queryKey:key});}});
 const listReady=allowed&&rows.isSuccess&&!rows.isFetching&&!rows.isError;
 const list=listReady?(rows.data??[]):[];
 const visible=list.slice(0,100);
 const active=visible.find(r=>r.id===selected&&r.status==="submitted"&&r.submitted_by!==userId);
 const busy=submit.isPending||decide.isPending;
 const draftReview=visible.find(r=>r.id===draftId&&r.status==="reviewed"&&r.evidence.difference_kind==="shortage");
 return <section className="border-t pt-4 space-y-3">
  <h3 className="font-bold">محاضر الجرد — مراجعة مستقلة</h3>
  <p className="text-xs text-muted-foreground">المراجعة تحفظ الدليل والقرار فقط؛ لا تعني اعتماد قيمة الزيادة أو السماح بالتسوية أو الترحيل.</p>
  {perms.isFetching&&<p role="status">جارٍ التحقق من الصلاحيات…</p>}
  {perms.isError&&<p role="alert" className="text-destructive">تعذر التحقق من صلاحيات المراجعة.</p>}
  {perms.isSuccess&&!perms.isFetching&&!allowed&&<p>المراجعة غير متاحة لصلاحياتك.</p>}
  {allowed&&<>
   {perms.data?.submit&&preview&&sent!==previewKey&&<div key={previewKey} className="space-y-2">
    <label className="flex gap-2 text-sm"><input type="checkbox" checked={confirm} disabled={busy} onChange={e=>setConfirmedKey(e.target.checked?previewKey:"")}/>أقر بإرسال المحضر للمراجعة المستقلة دون تسوية.</label>
    <Button disabled={busy||!confirm} onClick={()=>{if(confirm)submit.mutate(preview);}}>إرسال المحضر للمراجعة</Button>
   </div>}
   {sent&&sent===previewKey&&<p role="status">تم حفظ المحضر وإرساله للمراجعة.</p>}
   {submit.isError&&<p role="alert" className="text-destructive">تعذر إرسال المحضر. تحقق من الصلاحية أو المرجع المكرر أو تغير الرصيد. حدّث القائمة قبل إعادة المحاولة.</p>}
   <div className="flex gap-2 flex-wrap">
    <Button variant="outline" disabled={rows.isFetching||busy} onClick={()=>{setSelected("");setDraftId("");setExcessId("");setProposalReviewId("");setNote("");void rows.refetch();}}>تحديث المحاضر</Button>
    <Button variant="outline" disabled={!listReady||!visible.length} onClick={()=>exportToExcel(visible.map(r=>({الكيان:r.legal_entity_id,الفرع:r.branch_id,المستودع:r.warehouse_id,الصنف:r.item_id,العملة:r.currency,المرجع:r.reference,وقت_العد:r.evidence.counted_at,الكمية_الدفترية:r.evidence.recorded_quantity,الكمية_المعدودة:r.evidence.counted_quantity,الفرق:r.evidence.quantity_difference,قيمة_العجز:r.evidence.estimated_shortage_value??"غير متاحة",الحالة:labels[r.status],المعد:r.submitted_by,وقت_الإرسال:r.submitted_at,المراجع:r.reviewed_by,وقت_المراجعة:r.reviewed_at,الملاحظة:r.review_note,الترحيل:"غير مصرح"})),"inventory-count-reviews")}>تصدير المحاضر المعروضة</Button>
   </div>
   {rows.isFetching&&<p role="status">جارٍ تحميل المحاضر…</p>}
   {rows.isError&&<p role="alert" className="text-destructive">تعذر تحميل المحاضر أو التحقق من سلامتها.</p>}
   {listReady&&list.length>100&&<p className="text-xs text-muted-foreground">آخر 100 محضر فقط؛ ليس تقريرًا شاملاً.</p>}
   {listReady&&!visible.length&&<p className="text-sm text-muted-foreground">لا توجد محاضر مرئية في النطاق الحالي.</p>}
   {visible.map(r=><div key={r.id} className="border rounded-md p-3 space-y-2 text-sm">
    <div className="flex flex-wrap justify-between gap-2"><b>{r.reference}</b><span>{labels[r.status]}</span></div>
    <p>وقت العد: {new Date(r.evidence.counted_at).toLocaleString("ar-SA")}</p>
    <p>الدفترية: {r.evidence.recorded_quantity} — المعدودة: {r.evidence.counted_quantity} — الفرق: {r.evidence.quantity_difference}</p>
    <p>قيمة العجز التقديرية: {r.evidence.estimated_shortage_value??"غير متاحة"} {r.currency}</p>
    <p className="break-all text-xs text-muted-foreground">المعد: {r.submitted_by} — {new Date(r.submitted_at).toLocaleString("ar-SA")}</p>
    {r.reviewed_by&&<p className="break-all text-xs">المراجع: {r.reviewed_by} — {new Date(r.reviewed_at!).toLocaleString("ar-SA")} — {r.review_note}</p>}
    {perms.data?.decide&&r.status==="submitted"&&r.submitted_by!==userId&&<Button size="sm" variant="outline" disabled={busy} onClick={()=>{setSelected(r.id);setNote("");setDecision("reviewed");decide.reset();}}>مراجعة المحضر</Button>}
    {ONEXA_INVENTORY_SHORTAGE_PREVIEW_ENABLED&&perms.data?.draft===true&&r.status==="reviewed"&&r.evidence.difference_kind==="shortage"&&<Button size="sm" variant="outline" disabled={busy} onClick={()=>setDraftId(r.id)}>معاينة قيد العجز</Button>}
    {ONEXA_INVENTORY_EXCESS_VALUATION_ENABLED&&r.status==="reviewed"&&r.evidence.difference_kind==="excess"&&<Button size="sm" variant="outline" disabled={busy} onClick={()=>setExcessId(r.id)}>تقييم الزيادة</Button>}
    {ONEXA_INVENTORY_EXCESS_VALUATION_ENABLED&&excessId===r.id&&r.status==="reviewed"&&r.evidence.difference_kind==="excess"&&<InventoryExcessValuationPanel key={r.id} review={r} principal={principal} userId={userId} canCreate={perms.data?.draft===true} canDecide={perms.data?.decide===true} onClose={()=>setExcessId("")}/>}
    {ONEXA_INVENTORY_ADJUSTMENT_PROPOSAL_ENABLED&&r.status==="reviewed"&&r.evidence.difference_kind!=="none"&&<Button size="sm" variant="outline" onClick={()=>setProposalReviewId(s=>s===r.id?"":r.id)}>متابعة مقترح التسوية</Button>}
    {ONEXA_INVENTORY_ADJUSTMENT_PROPOSAL_ENABLED&&proposalReviewId===r.id&&r.status==="reviewed"&&r.evidence.difference_kind!=="none"&&<InventoryAdjustmentProposalPanel key={r.id} review={r} preview={null}/>}
   </div>)}
   {ONEXA_INVENTORY_SHORTAGE_PREVIEW_ENABLED&&perms.data?.draft===true&&draftReview&&<InventoryShortagePreviewPanel key={draftReview.id} review={draftReview} principal={principal} onClose={()=>setDraftId("")}/>}
   {active&&perms.data?.decide&&<div className="border rounded-md p-3 space-y-2">
    <p className="font-bold">قرار المراجعة: {active.reference}</p>
    <label className="block text-sm">القرار<select className="block w-full border rounded p-2 bg-background" value={decision} disabled={busy} onChange={e=>setDecision(e.target.value==="rejected"?"rejected":"reviewed")}><option value="reviewed">تمت المراجعة (دون ترحيل)</option><option value="rejected">رفض المحضر</option></select></label>
    <label className="block text-sm">ملاحظات القرار<Input value={note} disabled={busy} maxLength={1000} onChange={e=>setNote(e.target.value)}/></label>
    <Button disabled={busy||!note.trim()} onClick={()=>decide.mutate({id:active.id,d:decision,n:note.trim()})}>تسجيل القرار النهائي</Button>
   </div>}
   {decide.isError&&<p role="alert" className="text-destructive">تعذر تسجيل القرار؛ قد تغير الرصيد أو صدر قرار آخر أو لا توجد صلاحية.</p>}
  </>}
 </section>;
}
