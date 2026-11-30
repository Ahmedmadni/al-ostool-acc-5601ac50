export type CountScope={legal_entity_id:string;branch_id:string;warehouse_id:string;item_id:string;currency:string};
export type CountSnapshot=CountScope & {source:"MANUAL_COUNT_SNAPSHOT";recorded_quantity:string;recorded_value:string;balance_updated_at:string;snapshot_at:string;opening_balance_certified:false;physical_count_certified:false;adjustment_authorized:false};
export type CountPreview=Omit<CountSnapshot,"source"|"snapshot_at"> & {source:"MANUAL_COUNT_PREVIEW";counted_at:string;reference:string;counted_quantity:string;quantity_difference:string;difference_kind:"shortage"|"excess"|"none";estimated_shortage_value:string|null;excess_valuation_required:boolean};
const invalid=():never=>{throw new Error("تعذر التحقق من نتيجة الجرد.");};
function units(value:unknown,scale:number,negativeAllowed=false):bigint {
 if(typeof value!=="string"||!(new RegExp("^"+(negativeAllowed?"-?":"")+"[0-9]{1,"+(20-scale)+"}([.][0-9]{1,"+scale+"})?$")).test(value)) return invalid();
 const [w,f=""]=value.replace(/^-/,"").split(".");
 const result=BigInt(w)*10n**BigInt(scale)+BigInt(f.padEnd(scale,"0"));
 return value.startsWith("-")?-result:result;
}
function object(value:unknown):Record<string,unknown>{
 if(!value||typeof value!=="object"||Array.isArray(value))return invalid();
 return value as Record<string,unknown>;
}
function sameTime(a:unknown,b:unknown){return typeof a==="string"&&typeof b==="string"&&Number.isFinite(Date.parse(a))&&Date.parse(a)===Date.parse(b);}
function common(raw:unknown,scope:CountScope){
 const r=object(raw);
 for(const key of ["legal_entity_id","branch_id","warehouse_id","item_id","currency"] as const)if(r[key]!==scope[key])return invalid();
 if(r.opening_balance_certified!==false||r.physical_count_certified!==false||r.adjustment_authorized!==false||!sameTime(r.balance_updated_at,r.balance_updated_at))return invalid();
 units(r.recorded_quantity,6);units(r.recorded_value,4);
 return r;
}
export function validateCountSnapshot(raw:unknown,scope:CountScope):CountSnapshot{
 const r=common(raw,scope);
 if(r.source!=="MANUAL_COUNT_SNAPSHOT"||!sameTime(r.snapshot_at,r.snapshot_at)||Date.parse(r.snapshot_at as string)<Date.parse(r.balance_updated_at as string))return invalid();
 return r as unknown as CountSnapshot;
}
export function validateCountPreview(raw:unknown,snapshot:CountSnapshot,count:string,countedAt:string,reference:string):CountPreview{
 const r=common(raw,snapshot);
 const recorded=units(r.recorded_quantity,6),value=units(r.recorded_value,4),actual=units(r.counted_quantity,6);
 const diff=actual-recorded;
 if(r.source!=="MANUAL_COUNT_PREVIEW"||recorded!==units(snapshot.recorded_quantity,6)||value!==units(snapshot.recorded_value,4)
 ||r.balance_updated_at!==snapshot.balance_updated_at||actual!==units(count,6)||!sameTime(r.counted_at,countedAt)
 ||r.reference!==reference.trim()||units(r.quantity_difference,6,true)!==diff
 ||r.difference_kind!==(diff<0n?"shortage":diff>0n?"excess":"none")||r.excess_valuation_required!==(diff>0n))return invalid();
 if(diff<0n){const expected=(value*(-diff)*2n+recorded)/(2n*recorded);if(units(r.estimated_shortage_value,4)!==expected)return invalid();}
 else if(r.estimated_shortage_value!==null)return invalid();
 return r as unknown as CountPreview;
}
export function countQuantityValid(value:string){try{units(value,6);return true;}catch{return false;}}

export type CountReview = CountScope & {id:string;tenant_id:string;reference:string;evidence:CountPreview;status:"submitted"|"reviewed"|"rejected";submitted_by:string;submitted_at:string;reviewed_by:string|null;reviewed_at:string|null;review_note:string|null};
export function validateCountReview(raw:unknown,scope:CountScope,tenant:string):CountReview{
 const r=object(raw);
 for(const key of ["legal_entity_id","branch_id","warehouse_id","item_id","currency"] as const)if(r[key]!==scope[key])return invalid();
 if(r.tenant_id!==tenant||typeof r.id!=="string"||!r.id||typeof r.submitted_by!=="string"||!r.submitted_by
 ||typeof r.reference!=="string"||!r.reference.trim()||!sameTime(r.submitted_at,r.submitted_at))return invalid();
 if(r.status==="submitted"){
  if(r.reviewed_by!==null||r.reviewed_at!==null||r.review_note!==null)return invalid();
 }else if(r.status==="reviewed"||r.status==="rejected"){
  if(typeof r.reviewed_by!=="string"||!r.reviewed_by||r.reviewed_by===r.submitted_by||!sameTime(r.reviewed_at,r.reviewed_at)
  ||Date.parse(r.reviewed_at as string)<Date.parse(r.submitted_at as string)||typeof r.review_note!=="string"||!r.review_note.trim())return invalid();
 }else return invalid();
 const e=common(r.evidence,scope);
 if(typeof e.counted_quantity!=="string"||typeof e.counted_at!=="string"||typeof e.recorded_quantity!=="string"||typeof e.recorded_value!=="string"||typeof e.balance_updated_at!=="string")return invalid();
 if(!sameTime(e.counted_at,e.counted_at)||Date.parse(e.counted_at)>Date.parse(r.submitted_at as string)||Date.parse(e.balance_updated_at)>Date.parse(e.counted_at))return invalid();
 validateCountPreview(e,{...scope,source:"MANUAL_COUNT_SNAPSHOT",recorded_quantity:e.recorded_quantity,recorded_value:e.recorded_value,balance_updated_at:e.balance_updated_at,snapshot_at:e.counted_at,opening_balance_certified:false,physical_count_certified:false,adjustment_authorized:false},e.counted_quantity,e.counted_at,r.reference);
 return r as unknown as CountReview;
}

export type ShortageDraftInput={period:string;date:string;expense:string;reason:string};
export type ShortageDraft=CountScope & {source:"INVENTORY_SHORTAGE_JOURNAL_PREVIEW";review_id:string;reference:string;period_code:string;accounting_date:string;reason:string;shortage_quantity:string;estimated_amount:string;lines:[{account_code:string;debit:string;credit:string},{account_code:string;debit:string;credit:string}];reviewed_by:string;mapping_requires_finance_confirmation:true;opening_balance_certified:false;physical_count_certified:false;adjustment_authorized:false;posted:false};
export function validateShortageDraft(raw:unknown,review:CountReview,input:ShortageDraftInput):ShortageDraft{
 const r=object(raw);
 for(const k of ["legal_entity_id","branch_id","warehouse_id","item_id","currency"] as const)if(r[k]!==review[k])return invalid();
 if(review.status!=="reviewed"||review.evidence.difference_kind!=="shortage"||!review.reviewed_by||
 r.source!=="INVENTORY_SHORTAGE_JOURNAL_PREVIEW"||r.review_id!==review.id||r.reference!==review.reference||
 r.reviewed_by!==review.reviewed_by||r.period_code!==input.period||r.accounting_date!==input.date||r.reason!==input.reason.trim()||
 r.mapping_requires_finance_confirmation!==true||r.opening_balance_certified!==false||r.physical_count_certified!==false||
 r.adjustment_authorized!==false||r.posted!==false||!Array.isArray(r.lines)||r.lines.length!==2)return invalid();
 const amount=units(r.estimated_amount,4),quantity=units(r.shortage_quantity,6);
 if(amount<=0n||quantity<=0n||amount!==units(review.evidence.estimated_shortage_value,4)||quantity!==-units(review.evidence.quantity_difference,6,true))return invalid();
 const debit=object(r.lines[0]),credit=object(r.lines[1]);
 if(debit.account_code!==input.expense.trim()||typeof credit.account_code!=="string"||!credit.account_code.trim()||
 credit.account_code===debit.account_code||units(debit.debit,4)!==amount||units(debit.credit,4)!==0n||
 units(credit.debit,4)!==0n||units(credit.credit,4)!==amount)return invalid();
 return r as unknown as ShortageDraft;
}

export type ExcessValuation={review_id:string;tenant_id:string;unit_cost:string;quantity:string;total_value:string;valuation_reference:string;valuation_basis:string;submitted_by:string;submitted_at:string;status:"submitted"|"reviewed"|"rejected";reviewed_by:string|null;reviewed_at:string|null;review_note:string|null};
export function validateExcessValuation(raw:unknown,review:CountReview):ExcessValuation{
 const r=object(raw);
 if(review.status!=="reviewed"||review.evidence.difference_kind!=="excess"||r.review_id!==review.id||r.tenant_id!==review.tenant_id)return invalid();
 const qty=units(r.quantity,6),cost=units(r.unit_cost,6),total=units(r.total_value,4);
 if(qty<=0n||cost<=0n||total<=0n||qty!==units(review.evidence.quantity_difference,6)||total!==(qty*cost+50000000n)/100000000n)return invalid();
 if(typeof r.valuation_reference!=="string"||!r.valuation_reference.trim()||typeof r.valuation_basis!=="string"||!r.valuation_basis.trim()||typeof r.submitted_by!=="string"||!r.submitted_by||!sameTime(r.submitted_at,r.submitted_at))return invalid();
 if(r.status==="submitted"){if(r.reviewed_by!==null||r.reviewed_at!==null||r.review_note!==null)return invalid();}
 else if(r.status==="reviewed"||r.status==="rejected"){if(typeof r.reviewed_by!=="string"||!r.reviewed_by||r.reviewed_by===r.submitted_by||!sameTime(r.reviewed_at,r.reviewed_at)||Date.parse(r.reviewed_at as string)<Date.parse(r.submitted_at as string)||typeof r.review_note!=="string"||!r.review_note.trim())return invalid();}
 else return invalid();
 return r as unknown as ExcessValuation;
}
export type ExcessDraft=CountScope & {source:"INVENTORY_EXCESS_JOURNAL_PREVIEW";review_id:string;reference:string;period_code:string;accounting_date:string;reason:string;quantity:string;amount:string;valuation_reference:string;valuation_reviewed_by:string;offset_category:string;lines:ShortageDraft["lines"];mapping_requires_finance_confirmation:true;opening_balance_certified:false;physical_count_certified:false;adjustment_authorized:false;posted:false};
export function validateExcessDraft(raw:unknown,review:CountReview,valuation:ExcessValuation,input:{period:string;date:string;offset:string;reason:string}):ExcessDraft{
 const r=object(raw);
 validateExcessValuation(valuation,review);
 for(const k of ["legal_entity_id","branch_id","warehouse_id","item_id","currency"] as const)if(r[k]!==review[k])return invalid();
 if(valuation.status!=="reviewed"||r.source!=="INVENTORY_EXCESS_JOURNAL_PREVIEW"||r.review_id!==review.id||r.reference!==review.reference||r.valuation_reference!==valuation.valuation_reference||r.valuation_reviewed_by!==valuation.reviewed_by||
 r.period_code!==input.period||r.accounting_date!==input.date||r.reason!==input.reason.trim()||
 r.mapping_requires_finance_confirmation!==true||r.opening_balance_certified!==false||r.physical_count_certified!==false||r.adjustment_authorized!==false||r.posted!==false||
 !["liabilities","other_income","operating_expenses","other_expenses","cost_of_revenue"].includes(String(r.offset_category))||!Array.isArray(r.lines)||r.lines.length!==2)return invalid();
 const amount=units(r.amount,4);
 if(amount!==units(valuation.total_value,4)||units(r.quantity,6)!==units(valuation.quantity,6))return invalid();
 const d=object(r.lines[0]),c=object(r.lines[1]);
 if(typeof d.account_code!=="string"||!d.account_code.trim()||c.account_code!==input.offset.trim()||d.account_code===c.account_code||units(d.debit,4)!==amount||units(d.credit,4)!==0n||units(c.debit,4)!==0n||units(c.credit,4)!==amount)return invalid();
 return r as unknown as ExcessDraft;
}

export type AdjustmentPreview=ShortageDraft|ExcessDraft;
export type AdjustmentProposal=CountScope & {id:string;review_id:string;tenant_id:string;kind:"shortage"|"excess";period_code:string;accounting_date:string;offset_account_code:string;reason:string;evidence:AdjustmentPreview;submitted_by:string;submitted_at:string;status:"submitted"|"reviewed"|"rejected";reviewed_by:string|null;reviewed_at:string|null;review_note:string|null;cancelled_by?:string|null;cancelled_at?:string|null;cancellation_reason?:string|null};
export function validateAdjustmentProposal(raw:unknown,review:CountReview,valuation:ExcessValuation|null):AdjustmentProposal{
 const r=object(raw);
 for(const k of ["legal_entity_id","branch_id","warehouse_id","item_id","currency"] as const)if(r[k]!==review[k])return invalid();
 if(review.status!=="reviewed"||r.review_id!==review.id||r.tenant_id!==review.tenant_id||r.kind!==review.evidence.difference_kind||
 typeof r.id!=="string"||!r.id||typeof r.submitted_by!=="string"||!r.submitted_by||!sameTime(r.submitted_at,r.submitted_at)||
 typeof r.period_code!=="string"||!/^[0-9]{4}-(0[1-9]|1[0-2])$/.test(r.period_code)||
 typeof r.accounting_date!=="string"||!/^[0-9]{4}-[0-9]{2}-[0-9]{2}$/.test(r.accounting_date)||
 typeof r.offset_account_code!=="string"||!r.offset_account_code.trim()||typeof r.reason!=="string"||!r.reason.trim())return invalid();
 if(r.status==="submitted"){if(r.reviewed_by!==null||r.reviewed_at!==null||r.review_note!==null)return invalid();}
 else if(r.status==="reviewed"||r.status==="rejected"){
 if(typeof r.reviewed_by!=="string"||!r.reviewed_by||r.reviewed_by===r.submitted_by||!sameTime(r.reviewed_at,r.reviewed_at)||
 Date.parse(r.reviewed_at as string)<Date.parse(r.submitted_at as string)||typeof r.review_note!=="string"||!r.review_note.trim())return invalid();
 }else return invalid();
 // Backward-compatible read of the pre-release schema. Partial cancellation
 // metadata is never accepted.
 const cancellation=[r.cancelled_by,r.cancelled_at,r.cancellation_reason];
 if(!cancellation.every(v=>v===null||v===undefined)){
 if(r.status!=="reviewed"||typeof r.cancelled_by!=="string"||!r.cancelled_by||r.cancelled_by===r.submitted_by
 ||!sameTime(r.cancelled_at,r.cancelled_at)||Date.parse(r.cancelled_at as string)<Date.parse(r.reviewed_at as string)
 ||typeof r.cancellation_reason!=="string"||!r.cancellation_reason.trim())return invalid();
 }
 const input={period:r.period_code,date:r.accounting_date,reason:r.reason};
 if(r.kind==="shortage")validateShortageDraft(r.evidence,review,{...input,expense:r.offset_account_code});
 else if(r.kind==="excess"&&valuation)validateExcessDraft(r.evidence,review,valuation,{...input,offset:r.offset_account_code});
 else return invalid();
 return r as unknown as AdjustmentProposal;
}
export function adjustmentProposalArgs(preview:AdjustmentPreview){
 return {_review_id:preview.review_id,_period:preview.period_code,_date:preview.accounting_date,
 _offset:preview.lines[preview.source==="INVENTORY_SHORTAGE_JOURNAL_PREVIEW"?0:1].account_code,
 _reason:preview.reason,_confirmed_preview:preview};
}
