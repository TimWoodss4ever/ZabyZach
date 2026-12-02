import assert from 'node:assert/strict';
import {componentRequirementRows,requirementRole,requirementRoleOrder,purchaseBlocker,buildMrpDrafts} from '../src/mrpWorkspaceLogic.ts';
import {calculateMrp} from '../src/sharedMrp.ts';
const item=(sku,extra={})=>({sku,name:sku,category:'Ingredient',base_unit:'oz',purchase_unit:'bag',conversion_factor:10,lead_days:2,supplier_id:'supplier',active:true,selling_price:0,unit_cost:1,...extra});
const d={version:1,userId:'manager',revision:'test',today:'2026-12-01',items:[item('pizza',{base_unit:'each',selling_price:10}),item('dough',{base_unit:'each'}),item('flour'),item('cheese'),item('kit',{base_unit:'each',selling_price:5}),item('drink',{base_unit:'each',selling_price:2})],bom:[{parent_sku:'pizza',component_sku:'dough',quantity:1},{parent_sku:'pizza',component_sku:'cheese',quantity:2},{parent_sku:'dough',component_sku:'flour',quantity:4},{parent_sku:'kit',component_sku:'cheese',quantity:3}],locations:[{id:'A',name:'Store A',can_sell:true},{id:'B',name:'Store B',can_sell:true}],suppliers:[{id:'supplier',name:'Supplier',quoted_lead_days:3,erp_active:true}],orders:[{id:'one',erp_order_number:1,location_id:'A',pickup_at:'2026-12-05',status:'Order Placed',erp_prepared_at:null,erp_sale_id:null}],lines:[{order_id:'one',item_sku:'pizza',quantity:5}],stock:[{item_sku:'dough',location_id:'A',quantity:10}],receipts:[],production:[]};
let plan=calculateMrp(d),before=JSON.stringify(plan),dataBefore=JSON.stringify(d);
let rows=componentRequirementRows(d,plan.rows,'A');
assert.equal(rows.length,d.items.length,'every catalog parent and child is in the same table');assert.equal(new Set(rows.map(r=>r.item.sku)).size,rows.length,'shared ingredients have one row per SKU');
assert.deepEqual(rows.map(r=>r.item.sku).sort(),d.items.map(i=>i.sku).sort());assert.ok(rows.every(r=>r.location==='A'),'no other-location rows leak into the table');
for(const real of plan.rows.filter(r=>r.location==='A'))assert.equal(rows.find(r=>r.item.sku===real.item.sku),real,'preserve original stock, receipts, periods, sources and suggestions by reference');
const quietParent=rows.find(r=>r.item.sku==='kit');assert.ok(quietParent);assert.equal(plan.rows.some(r=>r.item.sku==='kit'&&r.location==='A'),false,'fixture covers the omitted-parent bug');
assert.equal(quietParent.onHand,0);assert.equal(quietParent.onOrder,0);assert.deepEqual(quietParent.gross,[0,0,0,0]);assert.deepEqual(quietParent.net,[0,0,0,0]);assert.deepEqual(quietParent.actions,[]);assert.match(purchaseBlocker(d,quietParent),/Production/);
const flour=rows.find(r=>r.item.sku==='flour');assert.deepEqual(flour.gross,[0,0,0,0],'prepared dough means no new flour demand');assert.deepEqual(flour.actions,[]);assert.match(purchaseBlocker(d,flour),/No purchase/);
const cheese=rows.find(r=>r.item.sku==='cheese');assert.equal(buildMrpDrafts(d,[cheese]).orders[0].lines[0].qty,1,'full visibility must not double purchase shared ingredients');
assert.equal(requirementRole(d,'pizza'),'Parent');assert.equal(requirementRole(d,'dough'),'Parent & component');assert.equal(requirementRole(d,'flour'),'Component');assert.equal(requirementRole(d,'drink'),'Standalone item');
assert.ok(requirementRoleOrder(d,'pizza')<requirementRoleOrder(d,'dough'));assert.ok(requirementRoleOrder(d,'dough')<requirementRoleOrder(d,'flour'));
assert.equal(JSON.stringify(plan),before,'display preparation must not mutate the net plan');assert.equal(JSON.stringify(d),dataBefore,'display preparation must not mutate shared data');assert.equal(JSON.stringify(calculateMrp(d)),before);
// Finished-parent stock covers all its children: they remain visible at zero,
// with no additional demand, and the real parent balance remains authoritative.
d.stock.push({item_sku:'pizza',location_id:'A',quantity:5});plan=calculateMrp(d);rows=componentRequirementRows(d,plan.rows,'A');assert.equal(rows.find(r=>r.item.sku==='pizza').onHand,5);assert.equal(rows.find(r=>r.item.sku==='cheese').actions.length,0);assert.equal(rows.length,d.items.length);
// An empty location still shows quiet parents, nested children and zero cells.
rows=componentRequirementRows(d,plan.rows,'B');assert.equal(rows.length,d.items.length);assert.ok(rows.every(r=>r.onHand===0&&r.actions.length===0&&r.gross.every(n=>n===0)));assert.equal(new Set(rows.map(r=>r.item.sku)).size,d.items.length);
console.log('PASS: one component-table row per parent/child SKU, quiet parents, nested roles, covered stock, zero-demand locations, unchanged original plan rows, and no new purchase demand.');
