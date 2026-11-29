// Render the actual POS component with synthetic transport. No production client.
import assert from 'node:assert/strict';
import {readFile,writeFile,mkdir} from 'node:fs/promises';
import {spawn} from 'node:child_process';
import {chromium} from 'playwright';
const output='test-results/pos',root=output+'/fixture';await mkdir(root,{recursive:true});
const source=await readFile('src/App.tsx','utf8');
const imports="import {pizzaImages} from '../../../src/pizzaImages';\nimport {CameraScanner} from '../../../src/CameraScanner';\nimport {printReceipt} from '../../../src/printReceipt';\nimport {NumberInput} from '../../../src/NumberInput';\nimport {cardError,cardSummary,detectCardBrand} from '../../../src/cardValidation';\n"+source.split('\n').filter(l=>l.includes("from 'react'")||l.includes("from 'lucide-react'")||l.includes("from './domain'")||l.includes("from './paymentFormatting'")).map(l=>l.replaceAll("'./","'../../../src/")).join('\n');
const types=source.slice(source.indexOf('type RecordSaleResult='),source.indexOf('type ReturnSaleLine='));
// Keep the real App formatter used by the extracted POS receipt, not a stub.
const receiptTime=source.split('\n').find(line=>line.startsWith('const receiptTime='));
assert.ok(receiptTime,'POS fixture dependency missing: receiptTime formatter in src/App.tsx');
const location=source.slice(source.indexOf('function LocationSelect('),source.indexOf('function StatCard('));
const pos=source.slice(source.indexOf('function POS('),source.indexOf('function Orders('));
const mock=`
import React from 'react';import {createRoot} from 'react-dom/client';
import {createPosCheckout} from '../../../src/posCheckout';
import type {PosCustomer} from '../../../src/posCheckout';
import '../../../src/style.css';
const usd=fmt,itm=(sku:string)=>items.find(i=>i.sku===sku)!;
const api={from:()=>({select:()=>({eq:()=>({maybeSingle:async()=>({data:{id:'test-store'}})})})}),rpc:async(name:string,args:any)=>{
 if(name==='erp_pos_customer'){await new Promise(r=>setTimeout(r,200));return {data:args.p_phone==='+18015550123'?{id:'shared-member',name:'Andrew',phone:args.p_phone,enrolled:true,points:120}:null};}
 (window as any).checkoutPayload=args;return {data:{sale_id:'test-sale',receipt_no:'TEST-001',subtotal:15,discount:5,tax:.725,total:10.725,cogs:4,rewards_earned:10,rewards_redeemed:100,rewards_balance:30}};
}};
const {loadPosCustomer,postPosSale,readPendingPosSale,recoverPosSale}=createPosCheckout(api,sessionStorage);
function Preview(){const [location,setLocation]=useState<Location>('Provo Campus Store'),[message,setMessage]=useState('');const state={sales:[],settings:{tax:.0725}} as unknown as AppState;return <div className="app-shell"><aside className="sidebar collapsed"><div className="brand">Z</div></aside><main className="main-area"><header className="topbar">Za by Zack / POS</header><div className="page-wrap"><div className="page-top"><div><div className="eyebrow">Za by Zach · POS</div><h1>POS</h1><p>Ring up an order, apply a discount, and keep inventory in sync.</p></div></div><POS state={state} location={location} setLocation={setLocation} onCommit={()=>{throw Error('Unexpected browser write')}} flash={setMessage}/><div role="status">{message}</div></div></main></div>};createRoot(document.getElementById('root')!).render(<Preview/>);`;
await writeFile(root+'/main.tsx',imports+'\n'+types+'\n'+location+'\n'+receiptTime+'\n'+pos+'\n'+mock);
await writeFile(root+'/index.html','<div id="root"></div><script type="module" src="/main.tsx"></script>');
await writeFile(root+'/vite.config.ts',`import {defineConfig} from 'vite';import react from '@vitejs/plugin-react';export default defineConfig({plugins:[react()],server:{host:'127.0.0.1',port:4179,strictPort:true,fs:{allow:[process.cwd()]}}});`);
const server=spawn(process.execPath,['node_modules/vite/bin/vite.js',root,'--config',root+'/vite.config.ts'],{stdio:['ignore','pipe','pipe']});let logs='';server.stdout.on('data',s=>logs+=s);server.stderr.on('data',s=>logs+=s);
let browser;const errors=[];
try{
 for(let n=0;n<100;n++){try{if((await fetch('http://127.0.0.1:4179')).ok)break;}catch{}if(n===99)throw Error(logs);await new Promise(r=>setTimeout(r,200));}
 browser=await chromium.launch({headless:true,...(process.env.CHROMIUM_PATH?{executablePath:process.env.CHROMIUM_PATH}: {})});const page=await browser.newPage({viewport:{width:1440,height:900}});page.on('pageerror',e=>errors.push(e.message));await page.goto('http://127.0.0.1:4179');await page.getByRole('heading',{name:'Current order'}).waitFor();
 // Diagnostic-only preflight: collect every configured viewport before the
 // unchanged assertions below can stop at the first failure. No styles change.
 const layoutDiagnostics=[];
 for(const [width,height] of [[1440,900],[1280,720],[1280,682],[1024,768],[1024,620],[390,844]]){
  await page.setViewportSize({width,height});await page.waitForTimeout(150);
  const measurement=await page.evaluate(()=>{
   const bounds=el=>{const r=el.getBoundingClientRect();return {top:r.top,bottom:r.bottom,left:r.left,right:r.right,width:r.width,height:r.height};};
   const describe=el=>{
    if(!el)return null;const s=getComputedStyle(el);
    return {tag:el.tagName,className:el.className,bounds:bounds(el),clientHeight:el.clientHeight,scrollHeight:el.scrollHeight,
     display:s.display,overflowY:s.overflowY,boxSizing:s.boxSizing,minHeight:s.minHeight,maxHeight:s.maxHeight,
     paddingTop:s.paddingTop,paddingBottom:s.paddingBottom,marginTop:s.marginTop,marginBottom:s.marginBottom,
     borderTopWidth:s.borderTopWidth,borderBottomWidth:s.borderBottomWidth,
     flex:s.flex,gridTemplateRows:s.gridTemplateRows,rowGap:s.rowGap,fontSize:s.fontSize,lineHeight:s.lineHeight};
   };
   const button=document.querySelector('.checkout-btn'),panel=document.querySelector('.cart-panel');
   const empty=document.querySelector('.cart-empty'),region=document.querySelector('.cart-lines');
   if(!button||!panel||!empty||!region)throw Error('POS diagnostic fixture is missing required elements');
   const b=bounds(button),p=bounds(panel),e=bounds(empty),r=bounds(region);
   const ancestors=[];
   for(let a=button.parentElement;a;a=a.parentElement){
    const detail=describe(a),v=detail.bounds;
    const topShortagePx=Math.max(0,v.top-b.top),bottomShortagePx=Math.max(0,b.bottom-v.bottom);
    ancestors.push({...detail,clipsVertically:/hidden|auto|scroll|clip/.test(detail.overflowY),topShortagePx,bottomShortagePx});
   }
   const elements={};
   for(const selector of ['.topbar','.page-wrap','.page-top','.pos-layout','.cart-panel','.cart-head','.pos-customer-details','.pos-customer-details summary','.cart-lines','.cart-empty','.pos-checkout-footer','.cart-options','.pos-tender','.totals','.checkout-btn','.payment-note'])elements[selector]=describe(document.querySelector(selector));
   const footer=document.querySelector('.pos-checkout-footer');
   return {viewport:{width:innerWidth,height:innerHeight},state:'empty',
    shortage:{checkoutAbovePanelPx:Math.max(0,p.top-b.top),checkoutBelowPanelPx:Math.max(0,b.bottom-p.bottom),
     checkoutBelowViewportPx:Math.max(0,b.bottom-innerHeight),
     emptyAboveRegionPx:Math.max(0,r.top-e.top),emptyBelowRegionPx:Math.max(0,e.bottom-r.bottom)},
    existingAssertionConditions:{checkoutNotClipped:ancestors.every(a=>!a.clipsVertically||(a.topShortagePx<=1&&a.bottomShortagePx<=1)),
     checkoutAtLeast40px:b.height>=40,checkoutWithinViewport:b.bottom<=innerHeight,
     emptyMessageContained:e.top>=r.top-1&&e.bottom<=r.bottom+1},
    elements,footerChildren:footer?[...footer.children].map(describe):[],buttonAncestors:ancestors};
  });
  layoutDiagnostics.push(measurement);
  console.log('POS_LAYOUT_SUMMARY '+JSON.stringify({viewport:measurement.viewport,shortage:measurement.shortage,conditions:measurement.existingAssertionConditions}));
  await writeFile(output+'/layout-measurements.json',JSON.stringify(layoutDiagnostics,null,2));
  await page.screenshot({path:`${output}/pos-diagnostic-empty-${width}-${height}.png`,fullPage:true});
 }
 console.log('POS_LAYOUT_MEASUREMENTS '+JSON.stringify(layoutDiagnostics));
 // Restore the original initial viewport; retain every existing assertion below.
 await page.setViewportSize({width:1440,height:900});await page.waitForTimeout(150);
 // A button may be inside the viewport yet clipped by an overflow:hidden panel.
 const checkoutDiagnostics=[];
 const assertCheckout=async(label)=>{
  const result=await page.locator('.checkout-btn').evaluate(button=>{
   const r=button.getBoundingClientRect();const clipped=[];
   for(let parent=button.parentElement;parent;parent=parent.parentElement){
    const style=getComputedStyle(parent),p=parent.getBoundingClientRect();
    if(/hidden|auto|scroll|clip/.test(style.overflowY)&&(r.top<p.top-1||r.bottom>p.bottom+1))clipped.push(parent.className);
   }
   const parts={};
   for(const selector of ['.cart-panel','.cart-head','.pos-customer-details','.pos-customer-details summary','.cart-lines','.pos-checkout-footer','.pos-tender','.totals','.pos-rewards-discount','.checkout-btn']){
    const el=document.querySelector(selector);if(!el){parts[selector]=null;continue;}
    const b=el.getBoundingClientRect(),s=getComputedStyle(el);
    parts[selector]={top:b.top,bottom:b.bottom,height:b.height,clientHeight:el.clientHeight,scrollHeight:el.scrollHeight,
     overflowY:s.overflowY,minHeight:s.minHeight,maxHeight:s.maxHeight,paddingTop:s.paddingTop,paddingBottom:s.paddingBottom,
     marginTop:s.marginTop,marginBottom:s.marginBottom,gridTemplateRows:s.gridTemplateRows};
   }
   return {clipped,bottom:r.bottom,height:r.height,viewport:innerHeight,width:innerWidth,parts};
  });
  checkoutDiagnostics.push({label,...result});
  console.log('POS_STATE_LAYOUT '+JSON.stringify({label,...result}));
  await writeFile(output+'/layout-state-measurements.json',JSON.stringify(checkoutDiagnostics,null,2));
  if(result.clipped.length||result.height<40||result.bottom>result.viewport){
   await page.screenshot({path:output+'/pos-failure-'+label.replace(/[^a-z0-9-]+/gi,'-')+'.png',fullPage:true});
  }
  assert.deepEqual(result.clipped,[],label+': checkout clipped by ancestor');
  assert.ok(result.height>=40,label+': checkout touch target shrank');
  assert.ok(result.bottom<=result.viewport,label+': checkout below viewport');
 };
 for(const [width,height] of [[1440,900],[1280,720],[1280,682],[1024,620]]){
  await page.setViewportSize({width,height});await page.waitForTimeout(150);
  await assertCheckout(`empty ${width}x${height}`);
  const empty=await page.locator('.cart-empty').evaluate(el=>{const r=el.getBoundingClientRect(),p=el.parentElement.getBoundingClientRect();return {top:r.top,bottom:r.bottom,parentTop:p.top,parentBottom:p.bottom};});
  assert.ok(empty.top>=empty.parentTop-1&&empty.bottom<=empty.parentBottom+1,`empty-order message clipped at ${width}x${height}: ${JSON.stringify(empty)}`);
  await page.screenshot({path:`${output}/pos-empty-${width}-${height}.png`,fullPage:true});
 }
 for(let n=0;n<15;n++)await page.locator('.product-tile').nth(n).click();
 await page.locator('.pos-menu-scroll').evaluate(el=>el.scrollTop=0);
 for(const [width,height] of [[1440,900],[1280,720],[1280,682],[1024,768],[1024,620]]){
  await page.setViewportSize({width,height});await page.waitForTimeout(200);
  await assertCheckout(`filled ${width}x${height}`);
  const button=page.getByRole('button',{name:'Complete sale',exact:true});const before=await button.boundingBox();assert.ok(before.y+before.height<=height,`checkout below viewport ${width}x${height}: ${JSON.stringify(before)}`);
  await page.locator('.pos-menu-scroll').evaluate(el=>el.scrollTop=el.scrollHeight);const after=await button.boundingBox();assert.equal(before.y,after.y,'menu moved checkout');
  const dimensions=await page.locator('.cart-lines').evaluate(el=>({client:el.clientHeight,scroll:el.scrollHeight}));assert.ok(dimensions.scroll>dimensions.client,'order does not independently scroll');
  await page.screenshot({path:`${output}/pos-${width}.png`,fullPage:true});
 }
 await page.setViewportSize({width:1440,height:900});await page.locator('.pos-customer-details summary').click();await page.getByLabel('Rewards phone').fill('8015550123');await page.getByText('Customer found · name filled in below').waitFor();assert.equal(await page.getByLabel('Name to call').inputValue(),'Andrew');await page.getByRole('checkbox',{name:/Use 100 points/}).check();
 // Additional coverage; every original assertion below remains unchanged.
 for(const [width,height] of [[1440,900],[1280,720],[1280,682],[1024,768],[1024,620]]){
  await page.setViewportSize({width,height});await page.waitForTimeout(200);
  await page.locator('.pos-customer-details').evaluate(el=>el.scrollTop=0);
  await assertCheckout(`expanded rewards ${width}x${height}`);
  const summary=await page.locator('.pos-customer-details summary').evaluate(el=>{const r=el.getBoundingClientRect(),p=el.parentElement.getBoundingClientRect();return {top:r.top,bottom:r.bottom,parentTop:p.top,parentBottom:p.bottom};});
  assert.ok(summary.top>=summary.parentTop-1&&summary.bottom<=summary.parentBottom+1,`rewards summary clipped at ${width}x${height}: ${JSON.stringify(summary)}`);
  assert.equal(await page.getByRole('checkbox',{name:/Use 100 points/}).isChecked(),true,'resizing must preserve selected POS redemption');
  await page.screenshot({path:`${output}/pos-expanded-rewards-${width}-${height}.png`,fullPage:true});
 }
 await page.setViewportSize({width:390,height:844});
 await page.getByRole('checkbox',{name:/Use 100 points/}).scrollIntoViewIfNeeded();
 assert.equal(await page.getByRole('checkbox',{name:/Use 100 points/}).isChecked(),true);
 await page.getByRole('button',{name:'Complete sale',exact:true}).scrollIntoViewIfNeeded();
 assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'filled expanded-rewards mobile horizontal overflow');
 assert.equal(await page.getByRole('button',{name:'Complete sale',exact:true}).isEnabled(),true,'mobile sale control remains usable');
 await page.screenshot({path:output+'/pos-mobile-filled-expanded-rewards.png',fullPage:true});
 // Exercise the existing simulated-card controls in the changed compact layout, without another sale.
 await page.setViewportSize({width:1280,height:720});
 await page.locator('#pos-payment-method').selectOption('Card (simulated)');
 const cardFields={'#pos-card-name':'Fixture Customer','#pos-card-number':'4242424242424242','#pos-card-expiry':'12/'+String(new Date().getFullYear()+2).slice(-2),'#pos-card-cvc':'123','#pos-card-zip':'84601'};
 for(const [selector,value] of Object.entries(cardFields))await page.locator(selector).fill(value);
 for(const [width,height] of [[1280,720],[1280,682],[1024,768],[1024,620]]){
  await page.setViewportSize({width,height});await page.waitForTimeout(200);
  for(const selector of Object.keys(cardFields)){
   const input=page.locator(selector);await input.scrollIntoViewIfNeeded();
   const bounds=await input.evaluate(el=>{const r=el.getBoundingClientRect(),parents=[];for(let p=el.parentElement;p;p=p.parentElement){const s=getComputedStyle(p),b=p.getBoundingClientRect();if(/hidden|auto|scroll|clip/.test(s.overflowY)&&(r.top<b.top-1||r.bottom>b.bottom+1))parents.push(p.className);}return {height:r.height,parents};});
   assert.deepEqual(bounds.parents,[],`card field ${selector} clipped at ${width}x${height}`);
   assert.ok(bounds.height>=30,'card entry touch target preserved');
   assert.ok((await input.inputValue()).trim(),'card entry value lost while resizing');
  }
  if(width>900)await assertCheckout(`expanded card and rewards ${width}x${height}`);
  assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),`card entry horizontal overflow at ${width}x${height}`);
  assert.equal(await page.getByRole('button',{name:'Complete sale',exact:true}).isEnabled(),true,'valid card entry remains submittable');
  await page.screenshot({path:`${output}/pos-card-${width}-${height}.png`,fullPage:true});
 }
 await page.locator('#pos-payment-method').selectOption('Cash');
 await page.setViewportSize({width:1280,height:682});await assertCheckout('expanded rewards');
 await page.screenshot({path:output+'/pos-rewards.png',fullPage:true});await page.getByRole('button',{name:'Complete sale',exact:true}).click();await page.getByText('TEST-001').first().waitFor();assert.match(await page.locator('.receipt-rewards').innerText(),/Earned 10 points · Balance 30/);assert.equal(await page.evaluate(()=>window.checkoutPayload.p_redeem),true);
 await page.getByRole('button',{name:'Close receipt'}).click();await page.setViewportSize({width:390,height:844});await page.screenshot({path:output+'/pos-mobile.png',fullPage:true});assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'mobile horizontal overflow');
 assert.deepEqual(errors,[]);console.log('PASS: actual POS browser at 1440/1280/1024 and mobile; menu/order scroll independently, checkout stays visible, shared lookup autofills, redemption and points receipt work.');
}catch(error){
 await writeFile(output+'/diagnostic.json',JSON.stringify({error:String(error),pageError:errors.join(' | '),server:logs.slice(-4000)},null,2));
 throw error;
}finally{await browser?.close();server.kill();}

// Run native IndexedDB migration/reload checks with the browser tools already
// installed by this job. Existing POS assertions above remain unchanged.
await import('./workspace-storage.mjs');

await import('./po-receiving.mjs');
await import('./label-redesign.mjs');
