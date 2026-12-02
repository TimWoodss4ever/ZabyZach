import {decodeCode128Line} from '../src/scanCode128.ts';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {purchaseOrderBarcode,resolveReceivingScan} from '../src/purchaseOrderScanning.ts';
import {searchSharedOrders} from '../src/sharedPurchasing.ts';
import {completePurchaseOrderCode} from '../src/purchaseOrderCode.ts';
import {findInvoices,invoiceNumber,invoiceSummary} from '../src/purchaseInvoices.ts';
const po={id:'33f7c487-da1b-4ff9-8958-073ec15acfcd',po_no:'PO-33F7C487DA1B4FF98958073EC15ACFCD',supplier_id:'s',ordered_at:'2026-12-01',expected_at:'2026-12-03',status:'Order Sent'};
const d={today:'2026-12-02',suppliers:[{id:'s',name:'Mountain Produce'}],orders:[po],items:[{sku:'1011',name:'Sliced mushrooms',barcode:'ZBZ-1011'}],lines:[{id:'line',purchase_order_id:po.id,item_sku:'1011',quantity_purchase:10,quantity_received_purchase:6}],invoices:[],payments:[]};
for(const q of [purchaseOrderBarcode(po),'  ]C0ZPO:'+po.id.toUpperCase()+'\r\n','ZPO:'+po.id.replaceAll('-',''),'ZPO：'+po.id,po.po_no,po.id]){assert.equal(resolveReceivingScan(d,q).kind,'receive',q);assert.equal(searchSharedOrders(d,q).orders[0].id,po.id,q);assert.equal(completePurchaseOrderCode(q),true);}
for(const status of ['Draft','Received','Closed']){const lookup=resolveReceivingScan({...d,orders:[{...po,status}]},purchaseOrderBarcode(po));assert.equal(lookup.kind,'detail');}
const collision={...d,items:[{sku:'1011',name:'Misleading item',barcode:'ZPO:unknown'}]};assert.equal(resolveReceivingScan(collision,'ZPO:unknown').kind,'none');assert.equal(searchSharedOrders(collision,'ZPO:unknown').items.length,0);
assert.equal(completePurchaseOrderCode('ZPO:'+po.id.slice(0,-1)),false);
const inv=(id,number,created,due='2026-12-08')=>({id,erp_invoice_number:number,purchase_order_id:po.id,amount:43.62,created_at:created,erp_invoice_date:'2026-12-01',due_at:due,paid_at:null});
d.invoices=Array.from({length:80},(_,n)=>inv('invoice-'+n,n+1,'2026-11-01T12:00:00Z','2026-11-30'));d.invoices.push(inv('new-invoice',81,'2026-12-02T12:00:00Z'));
assert.equal(findInvoices(d,'','All','newest')[0].id,'new-invoice');assert.equal(findInvoices(d,'INV-000081','All','newest')[0].id,'new-invoice');assert.equal(findInvoices(d,'invoice-1','All','newest').length,11,'search must include records beyond the first 30');
assert.equal(findInvoices(d,po.po_no,'All','newest').length,81);assert.equal(findInvoices(d,'mushrooms','All','newest').length,81);
const i=d.invoices[d.invoices.length-1];assert.equal(invoiceSummary(d,i).paymentDate,null);assert.equal(invoiceSummary(d,i).status,'Unpaid');
d.payments.push({id:'pay',invoice_id:i.id,amount:20,paid_on:'2026-12-02',reference:'Practice partial payment'});let m=invoiceSummary(d,i);assert.equal(m.status,'Partially paid');assert.equal(m.owed,23.62);assert.equal(m.paymentDate,'2026-12-02');assert.equal(findInvoices(d,'','Partially paid','newest').length,1);
d.today='2026-12-09';assert.equal(invoiceSummary(d,i).overdue,true);assert.ok(findInvoices(d,'new-invoice','Overdue','newest').length);
d.payments.push({id:'pay2',invoice_id:i.id,amount:23.62,paid_on:'2026-12-03',reference:'Balance'});m=invoiceSummary(d,i);assert.equal(m.status,'Paid');assert.equal(m.overdue,false);assert.equal(m.paymentDate,'2026-12-03');assert.equal(m.owed,0);
const legacy={...i,id:'legacy-uuid',erp_invoice_number:null,erp_invoice_date:null,paid_at:'2026-12-01'};assert.equal(invoiceSummary(d,legacy).paymentDate,'2026-12-01');assert.equal(invoiceSummary(d,legacy).status,'Paid');assert.equal(invoiceNumber(legacy),'INV-LEGACY-UUID');
const before=JSON.stringify(d);findInvoices(d,'','All','due');invoiceSummary(d,i);assert.equal(JSON.stringify(d),before,'invoice reading changed records');
const app=await readFile('src/App.tsx','utf8');assert.ok(app.includes("page==='Purchase Orders'||looksLikePurchaseOrderCode(search)"));
console.log('PASS: exact printed PO, scanner prefixes/terminators, UUID variants, final/draft guards, item namespace isolation; newest/search-all invoice lookup, unique numbers, partial/overdue/paid states and real payment dates without mutations.');

const printed=JSON.parse(await readFile('tests/fixtures/printed-po-scanline.json','utf8'));assert.equal(decodeCode128Line(printed.gray),printed.expected,'decode the supplied dense printed PO screenshot');
