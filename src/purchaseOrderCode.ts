// PO identifiers have their own namespace; never resolve a PO code as an item.
export function cleanPurchaseOrderCode(value:string){
 return value.normalize('NFKC').replace(/[\u2010-\u2015\u2212]/g,'-').replace(/^\s*\]C[01]/i,'').replace(/[\x00-\x1f\x7f]/g,'').trim();
}
const uuid=(value:string)=>{const compact=value.toLowerCase().replace(/-/g,'');return /^[a-f0-9]{32}$/.test(compact)?compact:null;};
export const looksLikePurchaseOrderCode=(value:string)=>/^(?:zpo\s*:|po-)/i.test(cleanPurchaseOrderCode(value))||uuid(cleanPurchaseOrderCode(value))!==null;
export function completePurchaseOrderCode(value:string){const q=cleanPurchaseOrderCode(value).replace(/^(?:zpo\s*:\s*|po-)/i,'');return uuid(q)!==null;}
export function matchesPurchaseOrderCode(po:{id:string;po_no:string},value:string){
 const q=cleanPurchaseOrderCode(value).toLowerCase();
 if(q===po.po_no.toLowerCase()||q===po.id.toLowerCase())return true;
 const code=q.replace(/^(?:zpo\s*:\s*|po-)/i,'');
 return uuid(code)!==null&&uuid(code)===uuid(po.id);
}
