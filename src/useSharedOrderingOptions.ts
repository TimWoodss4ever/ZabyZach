import {useEffect} from 'react';
import type {Dispatch,SetStateAction} from 'react';
import type {AppState} from './domain';
import {supabase} from './supabase';
// The local fields are compatibility mirrors, never a second editable source.
export function useSharedOrderingOptions(userId:string|undefined,role:string|undefined,setState:Dispatch<SetStateAction<AppState>>){
 useEffect(()=>{
  if(!userId||!role||!['Manager','Cashier'].includes(role))return;
  let active=true,running=false;
  const refresh=async()=>{if(!active||running||document.hidden)return;running=true;try{
   const {data:o,error}=await supabase.rpc('erp_ordering_options_read');if(error)throw Error(error.message);
   if(!o||![o.order_cost,o.holding_rate,o.safety_days,o.review_days].every((n:unknown)=>typeof n==='number'&&Number.isFinite(n))||o.order_cost<0||o.holding_rate<=0||o.safety_days<0||o.review_days<1)throw Error('Ordering options are invalid');
   if(active)setState(current=>{const next={orderCost:o.order_cost,holding:o.holding_rate,safetyDays:o.safety_days,reviewDays:o.review_days};return Object.entries(next).every(([key,value])=>current.settings[key as keyof typeof next]===value)?current:{...current,settings:{...current.settings,...next}};});
  }catch(error){if(active)console.warn('Shared ordering options could not refresh. Open Settings to retry.',error instanceof Error?error.message:'Read failed');}finally{running=false;}};
  void refresh();const timer=window.setInterval(()=>void refresh(),15000);
  window.addEventListener('erp-shared-purchasing-updated',refresh);window.addEventListener('focus',refresh);document.addEventListener('visibilitychange',refresh);
  return()=>{active=false;clearInterval(timer);window.removeEventListener('erp-shared-purchasing-updated',refresh);window.removeEventListener('focus',refresh);document.removeEventListener('visibilitychange',refresh);};
 },[userId,role,setState]);
}
