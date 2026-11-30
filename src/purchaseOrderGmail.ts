import {purchaseOrderEmail} from './sharedPurchasing.ts';
import type {PurchasingSnapshot,SharedPO} from './sharedPurchasing.ts';

// Open a compose screen only: no email is sent and no ERP records are changed.
// Reuse the existing message so Gmail and the default email app agree.
export function purchaseOrderGmail(d:PurchasingSnapshot,po:SharedPO){
 const email=new URL(purchaseOrderEmail(d,po));
 const gmail=new URL('https://mail.google.com/mail/');
 gmail.search=new URLSearchParams({
  view:'cm',fs:'1',to:decodeURIComponent(email.pathname),
  su:email.searchParams.get('subject')??'',body:email.searchParams.get('body')??'',
 }).toString();
 return gmail.href;
}
