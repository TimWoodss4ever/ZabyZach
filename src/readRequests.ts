// Deduplicate only explicitly read-only RPCs. Writes and auth never enter this path.
const reads=new Set(['erp_purchasing_snapshot_current','erp_planning_snapshot','erp_reporting_current','erp_dashboard_summary','erp_inventory_snapshot','erp_inventory_recorded_usage','erp_inventory_sample_usage','erp_barcode_catalog','erp_customer_availability','erp_customer_rewards_snapshot','erp_ordering_options_read']);
type Flight={promise:Promise<Response>;controller:AbortController;users:number;done:boolean};
export function coordinatedReadFetch(transport:typeof fetch,timeoutMs=25000):typeof fetch{
 const pending=new Map<string,Flight>();
 return async(input,init)=>{
  const request=new Request(input,init),rpc=new URL(request.url).pathname.match(/\/rest\/v1\/rpc\/([^/]+)$/)?.[1];
  if(!rpc)return transport(input,init);
  if(!reads.has(rpc)){pending.clear();try{return await transport(input,init);}finally{pending.clear();}}
  if(request.signal.aborted)throw new DOMException('Read cancelled','AbortError');
  const body=request.method==='GET'?'':await request.clone().text();
  const key=JSON.stringify([request.url,request.method,request.headers.get('authorization'),request.headers.get('apikey'),request.headers.get('accept-profile'),request.headers.get('content-profile'),body]);
  let flight=pending.get(key);
  if(!flight){
   const controller=new AbortController();
   flight={controller,users:0,done:false,promise:Promise.resolve(null as unknown as Response)};
   const current=flight;
   const timeout=setTimeout(()=>controller.abort(new DOMException('The read took too long. Please retry.','TimeoutError')),timeoutMs);
   current.promise=Promise.resolve().then(()=>transport(new Request(request,{signal:controller.signal}))).then(async response=>{
    // Buffer before sharing so a slow response body is covered by the deadline.
    const bytes=await response.arrayBuffer();return new Response(bytes,{status:response.status,statusText:response.statusText,headers:response.headers});
   }).finally(()=>{clearTimeout(timeout);current.done=true;if(pending.get(key)===current)pending.delete(key);});
   pending.set(key,current);
  }
  const current=flight;current.users++;
  return new Promise<Response>((resolve,reject)=>{
   let released=false;
   const release=()=>{if(released)return;released=true;request.signal.removeEventListener('abort',cancel);current.users--;if(!current.users&&!current.done){if(pending.get(key)===current)pending.delete(key);current.controller.abort();}};
   const cancel=()=>{release();reject(new DOMException('Read cancelled','AbortError'));};
   request.signal.addEventListener('abort',cancel,{once:true});
   if(request.signal.aborted){cancel();return;}
   current.promise.then(response=>{if(!released){release();resolve(response.clone());}},error=>{if(!released){release();reject(error);}});
  });
 };
}
