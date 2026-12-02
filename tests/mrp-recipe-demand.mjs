import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {calculateMrp,shiftDate} from '../src/sharedMrp.ts';
import {orderRecipeDemand,buildMrpDrafts} from '../src/mrpWorkspaceLogic.ts';
const d=JSON.parse(await readFile('tests/browser/fixture/fixture.json','utf8'));
d.today='2026-12-01';d.orders=[{id:'demo',erp_order_number:99,location_id:'provo',pickup_at:shiftDate(d.today,21),status:'Order Placed',erp_prepared_at:null,erp_sale_id:null}];
d.items.push({...d.items.find(i=>i.sku==='1018'),sku:'1053',name:'Coca-Cola Cherry (12 oz can)'});
d.lines=[{order_id:'demo',item_sku:'2002',quantity:3},{order_id:'demo',item_sku:'1053',quantity:12}];d.production=[];d.receipts=[];d.stock=[];
const expected={'2002':3,'1030':3,'1002':18,'1003':24,'1005':9,'1019':3,'1053':12};
const total=(map,sku)=>(map.get(sku)??[]).reduce((n,r)=>n+r.qty,0);
let demand=orderRecipeDemand(d,'provo');for(const [sku,qty]of Object.entries(expected)){assert.equal(total(demand,sku),qty);assert.equal(demand.get(sku)[0].date,'2026-12-22');}
let plan=calculateMrp(d);const at=sku=>plan.rows.find(r=>r.location==='provo'&&r.item.sku===sku);
assert.equal(at('1003').gross[3],24,'three-week orders explode before component stock netting');
const drafts=JSON.stringify(buildMrpDrafts(d,[at('1003')]));orderRecipeDemand(d,'provo');assert.equal(JSON.stringify(buildMrpDrafts(d,[at('1003')])),drafts,'recipe display does not change purchases');
d.stock=[{item_sku:'2002',location_id:'provo',quantity:3}];plan=calculateMrp(d);const before=JSON.stringify(d),planBefore=JSON.stringify(plan);demand=orderRecipeDemand(d,'provo');
for(const [sku,qty]of Object.entries(expected))assert.equal(total(demand,sku),qty,'finished pizza coverage cannot hide full recipe usage');
assert.equal(at('1003').gross[3],0);assert.equal(at('1003').actions.length,0,'prepared pizzas do not trigger duplicate ingredient purchases');assert.equal(JSON.stringify(d),before);assert.equal(JSON.stringify(plan),planBefore);
d.stock=[];d.receipts=[{id:'prepared',item_sku:'2002',location_id:'provo',due:'2026-12-21',quantity:3,kind:'Production'}];assert.equal(total(orderRecipeDemand(d,'provo'),'1003'),24);assert.equal(calculateMrp(d).rows.find(r=>r.location==='provo'&&r.item.sku==='1003').actions.length,0);
d.receipts=[];d.stock=[{item_sku:'1030',location_id:'provo',quantity:3}];assert.ok(total(orderRecipeDemand(d,'provo'),'1001')>0,'full nested recipe stays visible with prepared dough');
assert.equal(orderRecipeDemand(d,'orem').size,0,'location-specific');
for(const patch of [{erp_prepared_at:'2026-12-01'},{erp_sale_id:'legacy'},{status:'Cancelled'},{status:'Fulfilled'}]){const saved={...d.orders[0]};Object.assign(d.orders[0],patch);assert.equal(orderRecipeDemand(d,'provo').size,0);d.orders[0]=saved;}
d.lines[0].erp_substitutions={'1005':'__OMIT__','1002':'1003'};demand=orderRecipeDemand(d,'provo');assert.equal(total(demand,'1005'),0);assert.equal(total(demand,'1002'),0);assert.equal(total(demand,'1003'),42,'saved replacements and omissions respected');
d.lines[0].erp_substitutions={};d.orders[0].pickup_at='2026-12-29';assert.equal(orderRecipeDemand(d,'provo').size,0,'four-week end excluded for zero make leads');
console.log('PASS: 3 pepperoni pizzas and 12 Cherry Cokes three weeks out; recipe usage remains visible with finished-parent, dated output and dough coverage; unchanged purchase drafts, dates, locations, statuses and saved choices.');
