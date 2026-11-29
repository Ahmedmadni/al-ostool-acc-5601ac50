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
