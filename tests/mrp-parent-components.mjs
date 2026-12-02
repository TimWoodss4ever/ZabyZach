import assert from 'node:assert/strict';
import {parentComponentView,buildMrpDrafts} from '../src/mrpWorkspaceLogic.ts';
import {calculateMrp} from '../src/sharedMrp.ts';
const item=(sku,extra={})=>({sku,name:sku,category:'Ingredient',base_unit:'oz',purchase_unit:'bag',conversion_factor:10,lead_days:2,supplier_id:'supplier',active:true,selling_price:0,unit_cost:1,...extra});
const d={version:1,userId:'manager',revision:'test',today:'2026-12-01',items:[item('pizza',{base_unit:'each',selling_price:10}),item('dough',{base_unit:'each'}),item('flour'),item('cheese'),item('kit',{base_unit:'each',selling_price:5})],bom:[{parent_sku:'pizza',component_sku:'dough',quantity:1},{parent_sku:'pizza',component_sku:'cheese',quantity:2},{parent_sku:'dough',component_sku:'flour',quantity:4},{parent_sku:'kit',component_sku:'cheese',quantity:3}],locations:[{id:'A',name:'Store A',can_sell:true},{id:'B',name:'Store B',can_sell:true}],suppliers:[{id:'supplier',name:'Supplier',quoted_lead_days:3,erp_active:true}],orders:[{id:'one',erp_order_number:1,location_id:'A',pickup_at:'2026-12-05',status:'Order Placed',erp_prepared_at:null,erp_sale_id:null}],lines:[{order_id:'one',item_sku:'pizza',quantity:3},{order_id:'one',item_sku:'pizza',quantity:2}],stock:[{item_sku:'dough',location_id:'A',quantity:10}],receipts:[],production:[]};
let plan=calculateMrp(d);const dataBefore=JSON.stringify(d),planBefore=JSON.stringify(plan);
let groups=parentComponentView(d,'A'),pizza=groups.find(g=>g.item.sku==='pizza');
assert.equal(groups.length,3,'include every parent, even with no current order');
assert.deepEqual(pizza.nodes.map(n=>[n.item.sku,n.depth,n.perParent,n.total]),[['pizza',0,null,5],['dough',1,1,5],['flour',2,4,20],['cheese',1,2,10]]);
assert.equal(pizza.nodes[2].parentName,'dough');assert.deepEqual(pizza.orderNumbers,[1]);
assert.equal(plan.rows.find(r=>r.item.sku==='flour'&&r.location==='A').actions.length,0,'prepared dough covers flour in the net plan');
assert.ok(pizza.nodes.some(n=>n.item.sku==='flour'),'covered raw materials must still be visible');
assert.equal(JSON.stringify(d),dataBefore,'reference hierarchy must not mutate shared records');assert.equal(JSON.stringify(calculateMrp(d)),planBefore,'reference quantities must not change netting');
assert.equal(groups.find(g=>g.item.sku==='kit').quantity,0);assert.equal(groups.find(g=>g.item.sku==='kit').nodes[1].perParent,3);
const cheese=plan.rows.find(r=>r.item.sku==='cheese'&&r.location==='A');assert.equal(buildMrpDrafts(d,[cheese]).orders[0].lines[0].qty,1,'shared recipe references must not duplicate purchases');
// Full finished-parent stock also must not hide any children or order more.
d.stock.push({item_sku:'pizza',location_id:'A',quantity:5});
assert.equal(calculateMrp(d).rows.find(r=>r.item.sku==='cheese'&&r.location==='A').actions.length,0);
assert.equal(parentComponentView(d,'A').find(g=>g.item.sku==='pizza').nodes[3].total,10);
for(const [id,overrides] of [['cancelled',{status:'Cancelled'}],['prepared',{erp_prepared_at:'2026-12-02'}],['legacy',{erp_sale_id:'posted'}],['later',{pickup_at:'2026-12-29'}],['other',{location_id:'B'}]]){
 d.orders.push({...d.orders[0],id,erp_order_number:2,...overrides});d.lines.push({order_id:id,item_sku:'pizza',quantity:100});
}
assert.equal(parentComponentView(d,'A').find(g=>g.item.sku==='pizza').quantity,5,'exclude prepared, legacy, cancelled, other-location and outside-window orders');
d.lines[0].erp_substitutions={cheese:'__OMIT__'};assert.equal(parentComponentView(d,'A').find(g=>g.item.sku==='pizza').customized,true,'clearly label standard BOM for customized orders');
assert.equal(parentComponentView(d,'B').find(g=>g.item.sku==='pizza').quantity,100,'locations are independent');
d.orders=[];assert.ok(parentComponentView(d,'A').every(g=>g.quantity===0&&g.nodes.length>1),'empty demand still exposes complete recipes');
d.bom.push({parent_sku:'flour',component_sku:'pizza',quantity:1});assert.throws(()=>parentComponentView(d,'A'),/BOM cycle/);
console.log('PASS: all parents/children and nested levels visible; multiplied recipe quantities; covered finished/subassembly stock; unchanged net purchasing; location/status/horizon filters; customized recipe label and cycle guard.');
