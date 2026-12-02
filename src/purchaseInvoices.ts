import {dateOnly,invoiceOwedShared,invoicePaidShared,poLines} from './sharedPurchasing.ts';
import type {PurchasingSnapshot,SharedInvoice} from './sharedPurchasing.ts';
export type InvoiceStatus='Unpaid'|'Partially paid'|'Paid';
export const invoiceNumber=(i:SharedInvoice)=>i.erp_invoice_number!=null?'INV-'+String(i.erp_invoice_number).padStart(6,'0'):'INV-'+i.id.toUpperCase();
export function invoiceSummary(d:PurchasingSnapshot,i:SharedInvoice){
 const paid=invoicePaidShared(d,i),owed=invoiceOwedShared(d,i);
 const status:InvoiceStatus=owed<=.005?'Paid':paid>.005?'Partially paid':'Unpaid';
 const payments=d.payments.filter(p=>p.invoice_id===i.id).sort((a,b)=>a.paid_on.localeCompare(b.paid_on)||a.id.localeCompare(b.id));
 const last=payments[payments.length-1]?.paid_on;
 return{paid,owed,status,overdue:owed>.005&&dateOnly(i.due_at)<d.today,
  invoiceDate:i.erp_invoice_date??dateOnly(i.created_at),
  paymentDate:last??(i.paid_at?dateOnly(i.paid_at):null),payments};
}
export type InvoiceFilter='All'|'Unpaid'|'Partially paid'|'Paid'|'Overdue';
export type InvoiceSort='newest'|'oldest'|'due'|'balance';
export function findInvoices(d:PurchasingSnapshot,query:string,filter:InvoiceFilter,sort:InvoiceSort,poId?:string){
 const q=query.trim().toLowerCase();const orders=new Map(d.orders.map(p=>[p.id,p])),suppliers=new Map(d.suppliers.map(s=>[s.id,s.name]));
 const rows=d.invoices.filter(i=>{
  if(poId&&i.purchase_order_id!==poId)return false;
  const p=orders.get(i.purchase_order_id),m=invoiceSummary(d,i);
  if(filter!=='All'&&(filter==='Overdue'?!m.overdue:m.status!==filter))return false;
  if(!q)return true;
  const names=p?poLines(d,p.id).map(l=>d.items.find(it=>it.sku===l.item_sku)?.name??l.item_sku).join(' '):'';
  return [invoiceNumber(i),i.id,p?.po_no,p?.id,p?suppliers.get(p.supplier_id):'',names,m.invoiceDate,p?dateOnly(p.ordered_at):'',dateOnly(i.due_at),Number(i.amount).toFixed(2),...m.payments.map(x=>x.reference)].join(' ').toLowerCase().includes(q);
 });
 return rows.sort((a,b)=>{
  const newest=()=>b.created_at.localeCompare(a.created_at)||b.id.localeCompare(a.id);
  return sort==='due'?a.due_at.localeCompare(b.due_at)||newest():sort==='balance'?invoiceOwedShared(d,b)-invoiceOwedShared(d,a)||newest():sort==='oldest'?-newest():newest();
 });
}
