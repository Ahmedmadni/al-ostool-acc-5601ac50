import {useState} from "react";
import {useMutation,useQuery,useQueryClient} from "@tanstack/react-query";
import {useAuth} from "@/hooks/use-auth";
import {supabase} from "@/integrations/supabase/client";
import {Button} from "@/components/ui/button";
import {Input} from "@/components/ui/input";
import {exportToExcel} from "@/lib/export";
import {validateAdjustmentProposal,validateExcessValuation,adjustmentProposalArgs,type CountReview,type AdjustmentPreview,type AdjustmentProposal} from "@/lib/inventory/inventory-count-preview";
const db=supabase as any;
type Rights={read:boolean;draft:boolean;decide:boolean};
const statusLabel={submitted:"بانتظار المراجعة المالية",reviewed:"تمت المراجعة — غير مرحّل",rejected:"مرفوض"};
export function InventoryAdjustmentProposalPanel({review,preview}:{review:CountReview;preview:AdjustmentPreview|null}){
 const {user}=useAuth();
 const tenant=user?.app_metadata?.onexa_tenant_id;
 if(!user||typeof tenant!=="string"||tenant.trim()!==review.tenant_id)return null;
 return <Proposal key={user.id+":"+tenant+":"+review.id} review={review} preview={preview} principal={user.id+":"+tenant} userId={user.id}/>;
}
function Proposal({review,preview,principal,userId}:{review:CountReview;preview:AdjustmentPreview|null;principal:string;userId:string}){
 const cache=useQueryClient();
 const key=["inventory-adjustment-proposal",principal,review.id];
 const rights=useQuery({queryKey:["inventory-adjustment-permissions",principal],staleTime:0,gcTime:0,retry:false,queryFn:async():Promise<Rights>=>{
 const {data,error}=await db.rpc("onexa_inventory_count_review_permissions");if(error)throw error;
 if(!data||typeof data.read!=="boolean"||typeof data.draft!=="boolean"||typeof data.decide!=="boolean"||(!data.read&&(data.draft||data.decide)))throw Error("Invalid rights");
 return data;}});
 const allowed=rights.isSuccess&&!rights.isFetching&&!rights.isError&&rights.data.read;
 const row=useQuery({queryKey:key,enabled:allowed,staleTime:0,gcTime:0,retry:false,queryFn:async():Promise<AdjustmentProposal|null>=>{
 const {data,error}=await db.from("onexa_inventory_adjustment_proposals").select("*").eq("tenant_id",review.tenant_id).eq("review_id",review.id).limit(2);
 if(error)throw error;if(!Array.isArray(data)||data.length>1)throw Error("Invalid proposal list");if(!data.length)return null;
 let valuation=null;
 if(review.evidence.difference_kind==="excess"){const v=await db.rpc("onexa_get_excess_valuation",{_review_id:review.id});if(v.error)throw v.error;valuation=validateExcessValuation(v.data,review);}
 return validateAdjustmentProposal(data[0],review,valuation);
 }});
 const [confirmedKey,setConfirmedKey]=useState(""),[note,setNote]=useState(""),[decision,setDecision]=useState<"reviewed"|"rejected">("reviewed");
 const [sentId,setSentId]=useState("");
 const [cancelReason,setCancelReason]=useState("");
 const previewKey=preview?JSON.stringify(preview):"";
 const submit=useMutation({mutationFn:async(p:AdjustmentPreview)=>{
 const {data,error}=await db.rpc("onexa_submit_inventory_adjustment_proposal",adjustmentProposalArgs(p));if(error)throw error;
 if(typeof data!=="string"||!data)throw Error("Invalid receipt");return data;
 },onSuccess:async(id)=>{setSentId(id);setConfirmedKey("");await cache.invalidateQueries({queryKey:key});}});
 const decide=useMutation({mutationFn:async(args:{id:string;decision:"reviewed"|"rejected";note:string})=>{
 const {data,error}=await db.rpc("onexa_decide_inventory_adjustment_proposal",{_id:args.id,_decision:args.decision,_note:args.note});if(error)throw error;if(data!==args.id)throw Error("Invalid receipt");
 },onSuccess:async()=>{setNote("");await cache.invalidateQueries({queryKey:key});}});
 const cancel=useMutation({mutationFn:async(args:{id:string;reason:string})=>{
 const {data,error}=await db.rpc("onexa_cancel_reviewed_inventory_adjustment",{_id:args.id,_reason:args.reason});if(error)throw error;if(data!==args.id)throw Error("Invalid receipt");
 },onSuccess:async()=>{setCancelReason("");await cache.invalidateQueries({queryKey:key});}});
 const ready=allowed&&row.isSuccess&&!row.isFetching&&!row.isError;
 const proposal=ready?row.data:null;
 const busy=submit.isPending||decide.isPending||cancel.isPending;
 const canCancel=!!proposal&&proposal.status==="reviewed"&&!proposal.cancelled_at&&Object.prototype.hasOwnProperty.call(proposal,"cancelled_at")&&proposal.submitted_by!==userId&&rights.data?.decide===true;
 const canSubmit=ready&&!proposal&&!sentId&&rights.data?.draft===true&&!!preview&&preview.review_id===review.id;
 const canDecide=!!proposal&&proposal.status==="submitted"&&proposal.submitted_by!==userId&&rights.data?.decide===true;
 return <section className="border rounded-md p-3 space-y-3">
 <h4 className="font-bold">سجل مقترح التسوية — {review.reference}</h4>
 <p className="text-xs text-muted-foreground">حفظ المقترح وقرار المراجعة فقط. لا اعتماد ترحيل ولا تعديل في المخزون أو الأستاذ العام.</p>
 {(rights.isFetching||row.isFetching)&&<p role="status">جارٍ التحقق من المقترح والصلاحيات…</p>}
 {(rights.isError||row.isError)&&<p role="alert" className="text-destructive">تعذر التحقق من المقترح أو صلاحياته.</p>}
 {rights.isSuccess&&!rights.isFetching&&!allowed&&<p>عرض التسوية غير متاح لصلاحياتك.</p>}
 {allowed&&<Button variant="outline" size="sm" disabled={busy||row.isFetching} onClick={()=>{setConfirmedKey("");setNote("");setCancelReason("");submit.reset();decide.reset();cancel.reset();void row.refetch();}}>تحديث المقترح</Button>}
 {ready&&!proposal&&!preview&&<p>لا يوجد مقترح ظاهر لهذا المحضر. أنشئه من معاينة القيد بعد التحقق من الرصيد.</p>}
 {canSubmit&&preview&&<div className="space-y-2">
 <label className="flex gap-2 text-sm"><input type="checkbox" checked={!!previewKey&&confirmedKey===previewKey} disabled={busy} onChange={e=>setConfirmedKey(e.target.checked?previewKey:"")}/>أؤكد إرسال هذا القيد المحدد للمراجعة المستقلة دون ترحيل.</label>
 <Button disabled={busy||!previewKey||confirmedKey!==previewKey} onClick={()=>submit.mutate(preview)}>حفظ وإرسال المقترح</Button></div>}
 {sentId&&allowed&&<p role="status" className="break-all text-xs">أُعيد معرف المقترح: {sentId}. تحقق من السجل قبل أي إجراء آخر.</p>}
 {proposal&&<div className="space-y-2 text-sm">
 <p><b>{proposal.cancelled_at?"ملغى بعد المراجعة":statusLabel[proposal.status]}</b> — {proposal.kind==="shortage"?"عجز":"زيادة"}</p>
 <p>الفترة: {proposal.period_code} — التاريخ: {proposal.accounting_date} — العملة: {proposal.currency}</p>
 <p>السبب: {proposal.reason}</p>
 <table className="w-full"><thead><tr><th>الحساب</th><th>مدين</th><th>دائن</th></tr></thead><tbody>{proposal.evidence.lines.map(l=><tr className="border-t" key={l.account_code}><td>{l.account_code}</td><td>{l.debit}</td><td>{l.credit}</td></tr>)}</tbody></table>
 <p className="break-all text-xs">المعد: {proposal.submitted_by} — {new Date(proposal.submitted_at).toLocaleString("ar-SA")}</p>
 {proposal.reviewed_by&&<p className="break-all text-xs">المراجع: {proposal.reviewed_by} — {new Date(proposal.reviewed_at!).toLocaleString("ar-SA")} — {proposal.review_note}</p>}
 {proposal.status==="reviewed"&&!proposal.cancelled_at&&<p>حجز النطاق مستمر حتى إلغاء موثق أو ترحيل محكوم.</p>}
 {proposal.cancelled_at&&<p className="break-all">أُلغي بواسطة: {proposal.cancelled_by} — {new Date(proposal.cancelled_at).toLocaleString("ar-SA")} — {proposal.cancellation_reason}. أُتيح النطاق لمحضر جديد، وسجل المراجعة محفوظ.</p>}
 {canCancel&&<div className="border-t pt-2 space-y-2"><label>سبب إلغاء المقترح غير المرحّل<Input maxLength={1000} value={cancelReason} disabled={busy} onChange={e=>setCancelReason(e.target.value)}/></label><Button variant="outline" disabled={busy||!cancelReason.trim()} onClick={()=>cancel.mutate({id:proposal.id,reason:cancelReason.trim()})}>إلغاء المقترح وتحرير النطاق</Button></div>}
 {proposal.status==="rejected"&&<p>لإعادة التقديم يلزم محضر جديد؛ السجل الحالي محفوظ.</p>}
 <Button variant="outline" size="sm" disabled={busy} onClick={()=>exportToExcel(proposal.evidence.lines.map(l=>({المقترح:proposal.id,المحضر:review.reference,الكيان:proposal.legal_entity_id,الفرع:proposal.branch_id,المستودع:proposal.warehouse_id,الصنف:proposal.item_id,الفترة:proposal.period_code,التاريخ:proposal.accounting_date,العملة:proposal.currency,الحساب:l.account_code,مدين:l.debit,دائن:l.credit,السبب:proposal.reason,الحالة:proposal.cancelled_at?"ملغى بعد المراجعة":statusLabel[proposal.status],ملغي_بواسطة:proposal.cancelled_by??"",وقت_الإلغاء:proposal.cancelled_at??"",سبب_الإلغاء:proposal.cancellation_reason??"",المعد:proposal.submitted_by,المراجع:proposal.reviewed_by,الملاحظة:proposal.review_note,الترحيل:"غير مصرح"})),"inventory-adjustment-proposal")}>تصدير المقترح المحفوظ</Button>
 </div>}
 {canDecide&&proposal&&<div className="space-y-2 border-t pt-2">
 <label className="block">القرار<select className="block w-full border rounded p-2 bg-background" value={decision} disabled={busy} onChange={e=>setDecision(e.target.value==="rejected"?"rejected":"reviewed")}><option value="reviewed">تمت المراجعة دون ترحيل</option><option value="rejected">رفض المقترح</option></select></label>
 {decision==="reviewed"&&rights.data?.draft!==true&&<p>قبول المقترح يتطلب حاليًا صلاحية إعداد القيد أيضًا لإعادة احتسابه على الخادم.</p>}
 <label>ملاحظات القرار<Input maxLength={1000} value={note} disabled={busy} onChange={e=>setNote(e.target.value)}/></label>
 <Button disabled={busy||!note.trim()||(decision==="reviewed"&&rights.data?.draft!==true)} onClick={()=>decide.mutate({id:proposal.id,decision,note:note.trim()})}>تسجيل القرار النهائي</Button>
 </div>}
 {(submit.isError||decide.isError||cancel.isError)&&<p role="alert" className="text-destructive">تعذرت العملية. قد يتغير الرصيد أو الفترة أو الحساب، أو يوجد مقترح آخر يحجز النطاق، أو لا توجد صلاحية. حدّث السجل قبل إعادة المحاولة.</p>}
 </section>;
}
