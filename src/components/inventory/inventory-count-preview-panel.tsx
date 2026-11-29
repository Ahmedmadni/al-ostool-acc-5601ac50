import {useState} from "react";
import {useMutation,useQuery} from "@tanstack/react-query";
import {ONEXA_INVENTORY_COUNT_REVIEW_ENABLED} from "@/lib/runtime-flags";
import {InventoryCountReviewPanel} from "@/components/inventory/inventory-count-review-panel";
import {useAuth} from "@/hooks/use-auth";
import {supabase} from "@/integrations/supabase/client";
import {Card} from "@/components/ui/card";
import {Button} from "@/components/ui/button";
import {Input} from "@/components/ui/input";
import {exportToExcel} from "@/lib/export";
import {validateCountSnapshot,validateCountPreview,countQuantityValid,type CountScope,type CountSnapshot,type CountPreview} from "@/lib/inventory/inventory-count-preview";
type Entity={id:string;name_ar:string;base_currency:string};
type Branch={id:string;name_ar:string;legal_entity_id:string};
type Master={id:string;name_ar:string;sku?:string};
type Setup={entities:Entity[];branches:Branch[];warehouses:Master[];items:Master[]};
const db=supabase as any;
export function InventoryCountPreviewPanel(){
 const {user}=useAuth();const tenant=typeof user?.app_metadata?.onexa_tenant_id==="string"?user.app_metadata.onexa_tenant_id.trim():"";
 return user&&tenant?<CountPanel key={user.id+":"+tenant} principal={user.id+":"+tenant} tenant={tenant} userId={user.id}/>:null;
}
function CountPanel({principal,tenant,userId}:{principal:string;tenant:string;userId:string}){
 const [scope,setScope]=useState<CountScope>({legal_entity_id:"",branch_id:"",warehouse_id:"",item_id:"",currency:"SAR"});
 const setup=useQuery({queryKey:["inventory-count-setup",principal],retry:false,staleTime:0,gcTime:0,
 queryFn:async():Promise<Setup>=>{
  const [e,b,w,i]=await Promise.all([
   db.from("onexa_legal_entities").select("id,name_ar,base_currency").eq("is_active",true).order("name_ar"),
   db.from("onexa_branches").select("id,name_ar,legal_entity_id").eq("is_active",true).order("name_ar"),
   db.from("inventory_warehouses").select("id,name_ar").order("name_ar"),
   db.from("inventory_items").select("id,name_ar,sku").order("name_ar")]);
  const error=e.error??b.error??w.error??i.error;if(error)throw error;
  return {entities:e.data??[],branches:b.data??[],warehouses:w.data??[],items:i.data??[]};
 }});
 const valid=setup.isSuccess&&!setup.isFetching&&!setup.isError&&!!setup.data?.entities.some(e=>e.id===scope.legal_entity_id)
  &&!!setup.data.branches.some(b=>b.id===scope.branch_id&&b.legal_entity_id===scope.legal_entity_id)
  &&!!setup.data.warehouses.some(w=>w.id===scope.warehouse_id)&&!!setup.data.items.some(i=>i.id===scope.item_id)&&/^[A-Z]{3}$/.test(scope.currency);
 const select=(label:string,value:string,options:Master[],change:(v:string)=>void)=><label className="block text-sm">{label}<select className="mt-1 w-full rounded-md border bg-background p-2" value={value} onChange={e=>change(e.target.value)}><option value="">اختر</option>{options.map(o=><option key={o.id} value={o.id}>{o.name_ar}{o.sku?" — "+o.sku:""}</option>)}</select></label>;
 return <Card className="p-4 space-y-3">
  <h2 className="font-bold">معاينة فروق الجرد الفعلي — مخزون ONEXA المحكوم</h2>
  <p className="text-xs text-muted-foreground">مصدر مستقل عن طبقات FIFO القديمة. مقارنة لصنف واحد في نطاق محدد؛ لا تحفظ الجرد ولا تعتمد أو ترحّل تسوية.</p>
  {setup.isFetching&&<p role="status">جارٍ تحميل محددات الجرد…</p>}
  {setup.isError&&<p role="alert" className="text-destructive">تعذر تحميل محددات الجرد.</p>}
  {setup.isSuccess&&!setup.isFetching&&<div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
   {select("الكيان القانوني",scope.legal_entity_id,setup.data.entities,v=>setScope(s=>({...s,legal_entity_id:v,branch_id:"",warehouse_id:"",item_id:"",currency:setup.data.entities.find(e=>e.id===v)?.base_currency??"SAR"})))}
   {select("الفرع",scope.branch_id,setup.data.branches.filter(b=>b.legal_entity_id===scope.legal_entity_id),v=>setScope(s=>({...s,branch_id:v,warehouse_id:"",item_id:""})))}
   {select("المستودع",scope.warehouse_id,setup.data.warehouses,v=>setScope(s=>({...s,warehouse_id:v,item_id:""})))}
   {select("الصنف",scope.item_id,setup.data.items,v=>setScope(s=>({...s,item_id:v})))}
   <label className="text-sm">العملة<Input value={scope.currency} maxLength={3} onChange={e=>setScope(s=>({...s,currency:e.target.value.toUpperCase()}))}/></label>
  </div>}
  {valid&&<Comparison key={JSON.stringify(scope)} scope={scope} principal={principal} tenant={tenant} userId={userId}/>}
 </Card>;
}
function Comparison({scope,principal,tenant,userId}:{scope:CountScope;principal:string;tenant:string;userId:string}){
 const [snapshot,setSnapshot]=useState<CountSnapshot|null>(null);
 const [count,setCount]=useState("");const [date,setDate]=useState("");const [reference,setReference]=useState("");
 const [confirmed,setConfirmed]=useState(false);const [result,setResult]=useState<CountPreview|null>(null);
 const args={_legal_entity_id:scope.legal_entity_id,_branch_id:scope.branch_id,_warehouse_id:scope.warehouse_id,_item_id:scope.item_id,_currency:scope.currency};
 const get=useMutation({mutationFn:async()=>{const {data,error}=await db.rpc("onexa_inventory_count_snapshot",args);if(error)throw error;return validateCountSnapshot(data,scope);},
 onMutate:()=>{setSnapshot(null);setResult(null);setCount("");setDate("");setReference("");setConfirmed(false);},onSuccess:setSnapshot});
 const preview=useMutation({mutationFn:async()=>{
  if(!snapshot||!confirmed||!countQuantityValid(count)||!date||!reference.trim())throw new Error("بيانات الجرد غير مكتملة");
  const countedAt=new Date(date).toISOString();
  const {data,error}=await db.rpc("onexa_preview_inventory_count",{...args,_counted_quantity:count,_counted_at:countedAt,_reference:reference.trim(),
   _observed_quantity:snapshot.recorded_quantity,_observed_value:snapshot.recorded_value,_observed_updated_at:snapshot.balance_updated_at});
  if(error)throw error;return validateCountPreview(data,snapshot,count,countedAt,reference);
 },onMutate:()=>setResult(null),onSuccess:setResult});
 const busy=get.isPending||preview.isPending;
 const reset=()=>{setResult(null);preview.reset();};
 const output=!busy&&!preview.isError?result:null;
 return <div className="border-t pt-3 space-y-3">
  <Button variant="outline" disabled={busy} onClick={()=>{preview.reset();get.mutate();}}>جلب الرصيد الدفتري الحالي</Button>
  {get.isPending&&<p role="status">جارٍ التحقق من الرصيد…</p>}
  {get.isError&&<p role="alert" className="text-destructive">الرصيد غير متاح أو سجل الحركات غير متحقق منه أو لا توجد صلاحية.</p>}
  {snapshot&&<>
   <div className="grid sm:grid-cols-2 gap-2 text-sm">
    <p>الكمية الدفترية: <b>{snapshot.recorded_quantity}</b></p><p>القيمة الدفترية: <b>{snapshot.recorded_value} {scope.currency}</b></p>
    <p className="sm:col-span-2 text-xs text-muted-foreground">وقت جلب الرصيد: {new Date(snapshot.snapshot_at).toLocaleString("ar-SA")} — آخر تحديث: {new Date(snapshot.balance_updated_at).toLocaleString("ar-SA")}</p>
   </div>
   <div className="grid gap-3 sm:grid-cols-3">
    <label className="text-sm">الكمية المعدودة<Input disabled={busy} inputMode="decimal" value={count} onChange={e=>{setCount(e.target.value);reset();}}/></label>
    <label className="text-sm">وقت العد (التوقيت المحلي للجهاز)<Input type="datetime-local" step="1" disabled={busy} value={date} onChange={e=>{setDate(e.target.value);reset();}}/></label>
    <label className="text-sm">مرجع محضر الجرد<Input disabled={busy} maxLength={200} value={reference} onChange={e=>{setReference(e.target.value);reset();}}/></label>
   </div>
   <label className="flex items-start gap-2 text-sm"><input type="checkbox" checked={confirmed} disabled={busy} onChange={e=>{setConfirmed(e.target.checked);reset();}}/>أؤكد مطابقة الصنف والمستودع ووحدة القياس وأن وقت العد والكمية من المحضر الفعلي.</label>
   <div className="flex gap-2 flex-wrap">
    <Button disabled={busy||!confirmed||!countQuantityValid(count)||!date||!reference.trim()} onClick={()=>preview.mutate()}>فحص الفرق</Button>
    <Button variant="outline" disabled={!output} onClick={()=>{if(output)exportToExcel([{الكيان:output.legal_entity_id,الفرع:output.branch_id,المستودع:output.warehouse_id,الصنف:output.item_id,العملة:output.currency,المرجع:output.reference,وقت_العد:output.counted_at,الكمية_الدفترية:output.recorded_quantity,الكمية_المعدودة:output.counted_quantity,الفرق:output.quantity_difference,قيمة_العجز_التقديرية:output.estimated_shortage_value??"غير متاحة",الحالة:"معاينة غير معتمدة ولا تجيز التسوية"}],"inventory-count-preview");}}>تصدير المعاينة</Button>
   </div>
   {preview.isPending&&<p role="status">جارٍ إعادة التحقق من الرصيد…</p>}
   {preview.isError&&<p role="alert" className="text-destructive text-sm">تعذرت المقارنة. تحقق من وقت العد والرصيد؛ قد يكون الرصيد تغير أو سجل الحركات غير متحقق منه. أعد جلب الرصيد وأعد العد إذا لزم.</p>}
   {output&&<div className="border rounded-md p-3 space-y-1 text-sm">
    <p className="font-bold">{output.difference_kind==="shortage"?"عجز":output.difference_kind==="excess"?"زيادة":"لا فرق عددي"} — {output.quantity_difference}</p>
    {output.estimated_shortage_value!==null&&<p>قيمة العجز التقديرية: {output.estimated_shortage_value} {scope.currency}</p>}
    {output.excess_valuation_required&&<p>الزيادة تتطلب تقييمًا ماليًا مستقلاً.</p>}
    <p className="text-muted-foreground">نتيجة لحظة الفحص فقط؛ لا تُثبت صحة الجرد أو الافتتاح ولا تُجيز التسوية.</p>
   </div>}
  </>}
  {ONEXA_INVENTORY_COUNT_REVIEW_ENABLED&&<InventoryCountReviewPanel scope={scope} principal={principal} tenant={tenant} userId={userId} preview={output}/>}
 </div>;
}
