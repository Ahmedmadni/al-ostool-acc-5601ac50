// Only configured GL control accounts are compared. An external closing
// balance is user-attested, never fetched from an unscoped legacy table.
export const CONTROL_ROLES = [
 ["cash_or_bank","النقد والبنوك","assets"],
 ["accounts_receivable","العملاء","assets"],
 ["accounts_payable","الموردون","liabilities"],
 ["inventory","المخزون","assets"],
 ["fixed_asset_cost","تكلفة الأصول الثابتة","assets"],
] as const;
type Role=typeof CONTROL_ROLES[number][0];
type Mapping={account_role:string;account_code:string;is_active:boolean};
type Account={account_code:string;category:string;closing:string};
function units(value:string):bigint {
 if(!/^-?\d+(\.\d{1,4})?$/.test(value)) throw new Error("أدخل مبلغًا عشريًا صالحًا حتى أربع منازل.");
 const negative=value.startsWith("-");
 const [whole,fraction=""]=value.replace(/^-/,"").split(".");
 const n=BigInt(whole)*10000n+BigInt(fraction.padEnd(4,"0"));
 return negative?-n:n;
}
function decimal(n:bigint):string {
 const a=n<0n?-n:n;
 const f=(a%10000n).toString().padStart(4,"0").replace(/0+$/,"");
 return (n<0n?"-":"")+(a/10000n).toString()+(f?"."+f:"");
}
export function resolveControlAccounts(mappings:Mapping[],accounts:Account[]) {
 return CONTROL_ROLES.map(([role,label,category])=>{
   const candidates=mappings.filter(m=>m.account_role===role && m.is_active===true);
   const code=candidates.length===1?candidates[0].account_code:null;
   const matching=code?accounts.filter(a=>a.account_code===code):[];
   // Missing GL account is not evidence of a zero closing balance.
   const account=matching.length===1 && matching[0].category===category?matching[0]:null;
   const shared=code!==null && mappings.some(m=>m.is_active && m.account_role!==role && m.account_code===code &&
       CONTROL_ROLES.some(([r])=>r===m.account_role));
   return {role,label,accountCode:code,closing:account && !shared?account.closing:null};
 });
}
export function compareControlBalance(role:Role,ledgerSigned:string,externalNatural:string,reference:string,scopeConfirmed:boolean) {
 if(!scopeConfirmed || !reference.trim()) throw new Error("أكّد نطاق الرصيد وأدخل مرجع المستند.");
 if(!CONTROL_ROLES.some(([r])=>r===role)) throw new Error("حساب رقابي غير معروف.");
 // External payable balance is credit-positive; other roles debit-positive.
 const gl=units(ledgerSigned)*(role==="accounts_payable"?-1n:1n);
 const external=units(externalNatural.trim());
 return {ledger:decimal(gl),external:decimal(external),difference:decimal(gl-external),equal:gl===external};
}
