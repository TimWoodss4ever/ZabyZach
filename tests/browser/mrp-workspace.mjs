// Real browser interaction with synthetic data. No Supabase client is imported.
import assert from 'node:assert/strict';
import {spawn} from 'node:child_process';
import {mkdir,writeFile,readFile} from 'node:fs/promises';
import {chromium} from 'playwright';
const output='test-results/mrp';await mkdir(output,{recursive:true});
const server=spawn(process.execPath,['node_modules/vite/bin/vite.js','tests/browser/fixture','--config','tests/browser/fixture/vite.config.ts'],{stdio:['ignore','pipe','pipe']});
let logs='';server.stdout.on('data',s=>logs+=s);server.stderr.on('data',s=>logs+=s);
let browser,page;const errors=[];
try {
 for(let n=0;n<100;n++){try{if((await fetch('http://127.0.0.1:4178/')).ok)break;}catch{}if(n===99)throw Error(logs);await new Promise(resolve=>setTimeout(resolve,200));}
 browser=await chromium.launch({headless:true});
 page=await browser.newPage({viewport:{width:1440,height:1050}});
 page.on('pageerror',error=>errors.push(error.message));
 await page.goto('http://127.0.0.1:4178/');
 await page.getByRole('heading',{name:'Four-week material plan'}).waitFor();
 assert.equal(await page.locator('.mrpw-table tbody tr').count()>5,true);
 assert.equal(await page.getByRole('heading',{name:'Parent items & all components',exact:true}).count(),0,'the rejected separate hierarchy is removed');
 assert.equal(await page.getByLabel('Filter MRP requirements').inputValue(),'all','all parents and children are visible by default');
 const catalog=JSON.parse(await readFile('tests/browser/fixture/fixture.json','utf8'));
 const table=page.locator('.mrpw-table');
 assert.equal(await table.locator('tbody tr').count(),catalog.items.length);
 const displayed=await table.locator('tbody tr').evaluateAll(rows=>rows.map(row=>row.getAttribute('data-item-sku')));
 assert.equal(new Set(displayed).size,displayed.length,'the existing table has one row per SKU');
 assert.equal(await table.locator('tbody tr').first().getAttribute('data-item-role'),'Parent','parents are listed first');
 assert.equal(await table.locator('tr[data-item-sku="1030"]').getAttribute('data-item-role'),'Parent & component');
 assert.equal(await table.locator('tr[data-item-sku="1001"]').count(),1,'nested child remains in the same table');
 assert.equal(await page.locator('.mrpw-banner-symbol').evaluate(el=>getComputedStyle(el).backgroundColor),'rgb(9, 46, 83)','matches app navy');
 await page.screenshot({path:output+'/requirements-desktop.png',fullPage:true});
 await page.getByRole('button',{name:'Daily',exact:true}).click();await page.getByRole('button',{name:'Next week',exact:true}).click();assert.match(await page.locator('.mrpw-period-controls').innerText(),/Week 2/);assert.equal(await page.locator('.mrpw-table thead th').count(),14);await page.getByRole('button',{name:'Weekly',exact:true}).click();
 const planScroll=page.locator('.mrpw-table-scroll');assert.equal(await planScroll.evaluate(el=>el.scrollHeight>el.clientHeight),true,'long plans scroll inside the table');assert.match(await table.locator('thead').textContent(),/LEAD TIME/);assert.match(await table.locator('thead').textContent(),/SUGGESTED ACTION/);assert.match(await table.locator('tr[data-item-sku="1002"] .mrpw-lead-cell').innerText(),/7/);assert.match(await table.locator('tr[data-item-sku="1002"]').innerText(),/Order \d+ × #10 can/);assert.match(await table.locator('tr[data-item-sku="1002"]').innerText(),/Needed/);
 const madeShortage=table.locator('tr[data-item-sku="2002"]');assert.equal(await madeShortage.getByRole('checkbox').isEnabled(),true);assert.match(await madeShortage.innerText(),/Make in house/);await madeShortage.getByRole('button',{name:'Open Production for Large Pepperoni Pizza',exact:true}).click();assert.equal(await page.evaluate(()=>window.qaLog.filter(value=>value==='production').length),1,'made shortage routes to production without creating a purchase');
 await madeShortage.locator('.mrpw-item').click();await page.getByRole('dialog').waitFor();assert.match(await page.getByRole('dialog').innerText(),/Child components & availability/);assert.equal(await page.locator('.mrpw-parent-availability tbody tr').count(),5);assert.equal(await page.locator('.mrpw-parent-availability .mrpw-detail-scroll').evaluate(el=>el.scrollWidth<=el.clientWidth+1),true,'parent availability needs no sideways scrolling');assert.match(await page.locator('tr[data-child-sku="1002"]').innerText(),/150 oz/);await page.locator('tr[data-child-sku="1002"]').getByRole('button',{name:'Pizza sauce',exact:true}).click();await page.getByRole('dialog').getByRole('heading',{name:'Pizza sauce',exact:true}).waitFor();assert.match(await page.getByRole('dialog').innerText(),/Dated requirement calculation/);await page.keyboard.press('Escape');assert.equal(await page.getByRole('dialog').count(),0,'child drill-down receives dialog focus and Escape closes it');
 const selectAll=page.getByRole('checkbox',{name:'Select all visible MRP items'});
 const reviewDrafts=page.getByRole('button',{name:/Review PO drafts/});
 await selectAll.check();assert.equal(await selectAll.isChecked(),true);assert.equal(await reviewDrafts.isEnabled(),true);
 assert.equal(await page.locator('.mrpw-table tbody input[type=checkbox]:enabled:not(:checked)').count(),0,'select-all checks every eligible visible row');
 assert.equal(await page.locator('.mrpw-table tbody input[type=checkbox]:checked').count(),catalog.items.length,'all made, covered and purchased items can be selected for review');await page.getByRole('button',{name:/Review selected items/}).click();assert.match(await page.getByRole('dialog').innerText(),/Make in house/);await page.getByRole('button',{name:/^Review \d+ eligible purchase items?$/}).click();assert.equal(await page.locator('.mrpw-review-table tbody tr').filter({hasText:'Large Pepperoni Pizza'}).count(),0,'made items cannot leak into PO review');await page.getByRole('button',{name:'Back to plan',exact:true}).click();
 await selectAll.uncheck();assert.equal(await reviewDrafts.isEnabled(),false);
 const sauce=page.getByRole('checkbox',{name:'Select Pizza sauce for review',exact:true});
 assert.equal(await sauce.isEnabled(),true);await sauce.check();
 assert.equal(await reviewDrafts.isEnabled(),true);assert.equal(await table.locator('tr[data-item-sku="1002"]').getAttribute('data-selected'),'true');
 await sauce.focus();await page.keyboard.press('Space');assert.equal(await sauce.isChecked(),false);assert.equal(await reviewDrafts.isEnabled(),false);await page.keyboard.press('Space');assert.equal(await sauce.isChecked(),true);assert.equal(await reviewDrafts.isEnabled(),true);
 await table.locator('tbody tr').last().scrollIntoViewIfNeeded();assert.equal(await reviewDrafts.isVisible(),true);assert.equal(await reviewDrafts.evaluate(el=>{const r=el.getBoundingClientRect();return r.top>=0&&r.bottom<=innerHeight;}),true,'review remains in viewport while reading lower rows');

 await table.locator('tr[data-item-sku="1002"] .mrpw-item').click();
 let dialog=page.getByRole('dialog');await dialog.waitFor();
 assert.match(await dialog.innerText(),/Dated requirement calculation/);assert.match(await dialog.innerText(),/1 #10 can = 106 oz/);assert.match(await dialog.innerText(),/Order 4182/);
 await page.screenshot({path:output+'/component-calculation.png',fullPage:true});
 await page.keyboard.press('Escape');assert.equal(await page.getByRole('dialog').count(),0);
 assert.equal(await table.locator('tr[data-item-sku="1002"] .mrpw-item').evaluate(el=>document.activeElement===el),true,'dialog restores focus');
 await page.getByRole('button',{name:/Review PO drafts/}).click();dialog=page.getByRole('dialog');await dialog.waitFor();assert.match(await dialog.innerText(),/Review ingredient PO drafts/);
 assert.equal(await page.getByRole('radio',{name:/Cover confirmed demand/}).isChecked(),true);
 const minimumCost=await page.locator('.mrpw-review-total>b').innerText();
 await page.getByRole('radio',{name:/Include routine replenishment/}).check();
 assert.notEqual(await page.locator('.mrpw-review-total>b').innerText(),minimumCost,'routine choice must change purchase quantity/cost with this history');
 assert.match(await dialog.innerText(),/Raw EOQ/);assert.match(await dialog.innerText(),/2000|2,000/);
 await page.screenshot({path:output+'/eoq-purchase-review.png',fullPage:true});
 await page.getByRole('button',{name:/^Create \d+ supplier drafts?$/}).click();
 assert.match(await page.evaluate(()=>window.qaPurchase.orders[0].notes),/routine replenishment/);
 await page.waitForFunction(()=>window.qaLog.some(value=>Array.isArray(value)&&value.includes('1002')));
 assert.equal(await page.getByRole('dialog').count(),0);assert.equal(await sauce.isEnabled(),true,'existing draft can still be selected for read-only review');assert.match(await table.locator('tr[data-item-sku="1002"]').innerText(),/Draft to review/);
 await page.getByRole('tab',{name:'Recipes & BOMs',exact:true}).click();
 await page.locator('.mrpw-parent-list button').filter({hasText:'Large Pepperoni Pizza'}).click();
 assert.match(await page.locator('.mrpw-recipe-detail').innerText(),/House-made dough ball/);
 assert.equal(await page.locator('.mrpw-recipe-detail tbody tr').count(),5);
 await page.screenshot({path:output+'/recipes-desktop.png',fullPage:true});
 await page.getByRole('tab',{name:/Planning alerts/}).click();
 assert.match(await page.locator('.mrpw-alert-list').innerText(),/Overdue purchase/);
 await page.getByLabel('MRP planning location').selectOption('orem');
 await page.getByRole('heading',{name:'No planning alerts here'}).waitFor();
 await page.getByRole('tab',{name:/Planning alerts/}).focus();await page.keyboard.press('Home');
 assert.equal(await page.getByRole('tab',{name:'Requirements',exact:true}).getAttribute('aria-selected'),'true');
 await page.getByLabel('MRP planning location').selectOption('commissary');
 await page.getByRole('heading',{name:'No confirmed demand at this location'}).waitFor();
 assert.equal(await table.locator('tbody tr').count(),catalog.items.length,'empty-demand location still shows all parent and component rows');
 const quietParent=catalog.items.find(item=>catalog.bom.some(line=>line.parent_sku===item.sku));
 const quietRow=table.locator('tr[data-item-sku="'+quietParent.sku+'"]');
 assert.match(await quietRow.innerText(),/No demand/);
 assert.equal(await quietRow.getByRole('checkbox').isEnabled(),true,'quiet parent remains selectable for review');assert.match(await quietRow.innerText(),/Make in house/);assert.equal(await quietRow.getByRole('button',{name:/Open Production for/}).count(),0,'no production action for zero demand');assert.equal(await page.getByRole('checkbox',{name:'Select all visible MRP items'}).isEnabled(),true,'select-all works even when nothing is purchasable');
 await quietRow.locator('.mrpw-item').click();await page.getByRole('dialog').waitFor();await page.keyboard.press('Escape');

 await page.getByLabel('MRP planning location').selectOption('provo');
 await page.getByLabel('Search MRP components').fill('pepperoni');
 for(const text of await page.locator('.mrpw-item').allInnerTexts())assert.match(text.toLowerCase(),/pepperoni/);
 await page.getByRole('button',{name:'Clear MRP search'}).click();
 await page.getByLabel('Filter MRP requirements').selectOption('buy');
 assert.equal(await page.locator('.mrpw-item-icon.made').count(),0);
 await page.evaluate(()=>window.fixtureState.setError('Simulated refresh failure'));
 await page.getByRole('alert').waitFor();assert.equal(await page.getByRole('checkbox',{name:'Select all visible MRP items'}).isEnabled(),true,'read-only selection works even with stale data');
 await page.getByRole('button',{name:'Refresh',exact:true}).click();await page.waitForFunction(()=>!document.querySelector('[role="alert"]'));
 for(const width of [1920,1600,1440,960,768,390,360]){
  await page.setViewportSize({width,height:1000});
  await page.evaluate(()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve))));
  const overflowDetail=await page.evaluate(()=>[...document.querySelectorAll('body *')].filter(el=>!el.closest('.mrpw-table-scroll,.mrpw-detail-scroll,.table-scroll')&&el.getBoundingClientRect().right>innerWidth+1).map(el=>({name:el.className||el.tagName,right:Math.round(el.getBoundingClientRect().right),width:Math.round(el.getBoundingClientRect().width)})).sort((a,b)=>b.right-a.right).slice(0,3));
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth+1),true,'overflow at '+width+' '+await page.evaluate(()=>JSON.stringify({scroll:document.documentElement.scrollWidth,x:scrollX,body:document.body.getBoundingClientRect().width,boxes:[...document.querySelectorAll('.main-area,.topbar,.page-wrap,.mrpw,.mrpw-plan-panel')].map(e=>[e.className,e.clientWidth,e.scrollWidth])}))+': '+JSON.stringify(overflowDetail));
  assert.equal(await planScroll.evaluate(el=>el.scrollWidth<=el.clientWidth+1),true,'no sideways plan scrolling at '+width);
  assert.equal(await table.locator('tbody tr').first().evaluate(el=>el.getBoundingClientRect().width<=el.closest('.mrpw-table-scroll').clientWidth+1),true,'each item fits its container at '+width);
  assert.equal(await reviewDrafts.evaluate(el=>{const r=el.getBoundingClientRect();return r.left>=0&&r.right<=innerWidth+1;}),true,'review button fits at '+width);
  await page.screenshot({path:output+'/requirements-'+width+'.png',fullPage:true});
 }
 await page.locator('.mrpw-item').filter({hasText:'Shredded mozzarella'}).click();
 await page.getByRole('dialog').waitFor();
 assert.equal(await page.getByRole('dialog').evaluate(el=>{const r=el.getBoundingClientRect();return r.left>=0&&r.right<=innerWidth+1;}),true,'mobile dialog fits viewport');
 await page.screenshot({path:output+'/detail-mobile.png',fullPage:true});
 await page.keyboard.press('Escape');
 // Three pepperoni pizzas, three weeks out, covered by finished pizzas.
 // Ingredient recipe demand must still appear in the existing weekly/daily cells.
 await page.evaluate(()=>window.fixtureState.setData(current=>({...current,today:'2026-12-01',orders:[{id:'three-pizzas',erp_order_number:99,location_id:'provo',pickup_at:'2026-12-22T17:00:00-07:00',status:'Order Placed',erp_prepared_at:null,erp_sale_id:null}],lines:[{order_id:'three-pizzas',item_sku:'2002',quantity:3}],production:[],receipts:[],stock:[{item_sku:'2002',location_id:'provo',quantity:3}]})));
 await page.getByLabel('Filter MRP requirements').selectOption('demand');
 const coveredCheese=table.locator('tr[data-item-sku="1003"]');
 await coveredCheese.waitFor();
 assert.match(await coveredCheese.innerText(),/24/);assert.match(await coveredCheese.innerText(),/Order recipe demand/);assert.match(await coveredCheese.innerText(),/Covered by prepared stock/);assert.equal(await coveredCheese.getByRole('checkbox').isEnabled(),true);await coveredCheese.getByRole('checkbox').check();await page.getByRole('button',{name:/Review selected items/}).click();assert.match(await page.getByRole('dialog').innerText(),/Stock covers demand/);assert.equal(await page.getByRole('dialog').getByRole('button',{name:/eligible purchase/}).count(),0,'covered selections never become purchases');await page.getByRole('button',{name:'Back to plan',exact:true}).click();assert.match(await coveredCheese.innerText(),/Stock covers demand/);
 await page.getByRole('button',{name:'Daily',exact:true}).click();for(let n=0;n<3&&await page.getByRole('button',{name:'Previous week',exact:true}).isEnabled();n++)await page.getByRole('button',{name:'Previous week',exact:true}).click();for(let n=0;n<3;n++)await page.getByRole('button',{name:'Next week',exact:true}).click();assert.match(await coveredCheese.innerText(),/24/);
 await coveredCheese.locator('.mrpw-item').click();assert.match(await page.getByRole('dialog').innerText(),/Order recipe demand: 24 oz/);await page.keyboard.press('Escape');
 assert.deepEqual(errors,[],'no client-side runtime errors');
 assert.equal(await page.evaluate(()=>window.qaLog.filter(Array.isArray).length),1,'one deliberate draft save, no automatic writes');
 console.log('PASS: browser tabs/keyboard, location and search filters, exact recipe rows, dated detail, selected draft review, duplicate guard, focus restoration, stale state, navy theme, desktop/mobile overflow and dialog bounds. Synthetic data only.');
} catch(error) {
 let body='';try{body=await page.locator('body').innerText();await page.screenshot({path:output+'/failure.png',fullPage:true});}catch{}
 await writeFile(output+'/diagnostic.json',JSON.stringify({error:String(error),pageError:errors.join(' | '),server:logs.slice(-4000),body:body.slice(0,6000)},null,2));
 throw error;
} finally {if(browser)await browser.close();server.kill('SIGTERM');}
