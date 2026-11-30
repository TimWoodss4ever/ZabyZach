import assert from 'node:assert/strict';
import {setTimeout as pause} from 'node:timers/promises';
import {coordinatedReadFetch} from '../src/readRequests.ts';
const url='https://example.test/rest/v1/rpc/erp_planning_snapshot';
let calls=0,release;
const read=coordinatedReadFetch(async()=>{calls++;await new Promise(r=>release=r);return new Response('{"stock":4}');});
const req=(token='a',signal)=>({method:'POST',headers:{authorization:token,'content-type':'application/json'},body:'{}',signal});
const a=read(url,req()),b=read(url,req());await pause(20);assert.equal(calls,1);release();assert.deepEqual(await (await a).json(),{stock:4});assert.deepEqual(await (await b).json(),{stock:4});
const c=read(url,req());await pause(20);assert.equal(calls,2,'settled responses must never be reused after a write');release();await c;
let releases=[];calls=0;const isolated=coordinatedReadFetch(async()=>{calls++;await new Promise(r=>releases.push(r));return new Response('{}');});
const x=isolated(url,req('manager')),y=isolated(url,req('customer'));await pause(20);assert.equal(calls,2,'accounts must never share a pending result');releases.forEach(r=>r());await Promise.all([x,y]);
let aborts=0;releases=[];calls=0;const cancel=coordinatedReadFetch(async request=>{calls++;request.signal.addEventListener('abort',()=>aborts++);await new Promise(r=>releases.push(r));return new Response('{}');});
const ac=new AbortController();const one=cancel(url,req('same',ac.signal)).catch(e=>e.name),two=cancel(url,req('same'));await pause(20);ac.abort();assert.equal(await one,'AbortError');assert.equal(aborts,0,'one cancelled consumer must not abort another');releases[0]();await two;
let writes=0;const direct=coordinatedReadFetch(async()=>{writes++;return new Response('{}');});await Promise.all([direct(url.replace('erp_planning_snapshot','erp_purchasing_write'),req()),direct(url.replace('erp_planning_snapshot','erp_purchasing_write'),req())]);assert.equal(writes,2,'never coalesce a write');
const deadline=coordinatedReadFetch(async request=>new Promise((_,reject)=>{request.signal.addEventListener('abort',()=>reject(request.signal.reason));}),20);await assert.rejects(deadline(url,req()),{name:'TimeoutError'});
// A mutation separates pre-write and post-write reads even when the old read is pending.
releases=[];calls=0;const versioned=coordinatedReadFetch(async request=>{if(new Request(request).url.endsWith('erp_purchasing_write'))return new Response('{}');calls++;await new Promise(r=>releases.push(r));return new Response('{}');});
const old=versioned(url,req());await pause(10);await versioned(url.replace('erp_planning_snapshot','erp_purchasing_write'),req());const next=versioned(url,req());await pause(10);assert.equal(calls,2);releases.forEach(r=>r());await Promise.all([old,next]);
console.log('PASS: same-account reads coalesce, accounts stay isolated, independent cancellation, read deadlines, writes unchanged and mutation invalidation.');
// Frozen synthetic demand verifies that a 28-day supplier promise is actually
// used by the existing four-week planner (not merely displayed on a supplier).
const {calculateMrp,planLead}=await import('../src/sharedMrp.ts');
const shirt={sku:'shirt',name:'T-shirt',category:'Merchandise',base_unit:'each',purchase_unit:'each',conversion_factor:1,lead_days:28,supplier_id:'s',active:true,selling_price:15,unit_cost:1};
const fixture={version:1,today:'2026-11-30',userId:'qa',items:[shirt],bom:[],locations:[{id:'store',name:'Store',can_sell:true}],suppliers:[{id:'s',name:'Customshirt Co.',quoted_lead_days:28,erp_active:true}],orders:[{id:'o',order_no:1,status:'Order Placed',location_id:'store',pickup_at:'2026-12-24T17:00:00Z',erp_sale_id:null}],lines:[{order_id:'o',item_sku:'shirt',quantity:2}],stock:[],receipts:[],production:[],purchaseDrafts:[]};
const plan=calculateMrp(fixture);assert.equal(planLead(fixture,shirt),28);assert.deepEqual(plan.rows[0].gross,[0,0,0,2]);assert.equal(plan.rows[0].actions[0].orderBy,'2026-11-26');
console.log('PASS: a week-four T-shirt requirement uses the full 28-day supplier lead time for its order-by date.');
