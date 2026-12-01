-- Multi-line returns and exchanges. Exchanges create a confirmed sales order;
-- standard order preparation/fulfillment posts the replacement sale and its BOM usage.
begin;
select pg_advisory_xact_lock(1179468369,1201002);

do $$begin
 if to_regprocedure('public.erp_create_pickup_order(uuid,jsonb)') is null
   or to_regprocedure('public.erp_pickup_progress(uuid,text)') is null
   or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='sales_orders' and column_name='erp_sale_id') then
  raise exception 'Apply the current sales-order fulfillment migrations before multi-item exchanges';
 end if;
end $$;

alter table public.sales_returns add column if not exists replacement_order_id uuid;
do $$begin
 if not exists(select 1 from pg_constraint where conrelid='public.sales_returns'::regclass and conname='sales_returns_replacement_order_id_fkey') then
  alter table public.sales_returns add constraint sales_returns_replacement_order_id_fkey
   foreign key(replacement_order_id) references public.sales_orders(id);
 end if;
 if not exists(select 1 from pg_constraint where conrelid='public.sales_returns'::regclass and conname='sales_returns_replacement_order_id_key') then
  alter table public.sales_returns add constraint sales_returns_replacement_order_id_key unique(replacement_order_id);
 end if;
end $$;

alter table public.sales_returns drop constraint if exists sales_returns_check;
alter table public.sales_returns add constraint sales_returns_exchange_link_check check (
 (transaction_type='Return' and replacement_sale_id is null and replacement_order_id is null
  and replacement_total=0 and settlement_net=-refund_total)
 or
 (transaction_type='Exchange' and (replacement_sale_id is not null or replacement_order_id is not null)
  and settlement_net=replacement_total-refund_total)
);

create or replace function public.erp_link_exchange_fulfillment_sale()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if new.erp_sale_id is not null and new.erp_sale_id is distinct from old.erp_sale_id then
  update public.sales_returns
     set replacement_sale_id=new.erp_sale_id
   where replacement_order_id=new.id and transaction_type='Exchange'
     and replacement_sale_id is null;
 end if;
 return new;
end $$;
revoke all on function public.erp_link_exchange_fulfillment_sale() from public,anon,authenticated;
drop trigger if exists erp_link_exchange_fulfillment_sale on public.sales_orders;
create trigger erp_link_exchange_fulfillment_sale
 after update of erp_sale_id on public.sales_orders
 for each row execute function public.erp_link_exchange_fulfillment_sale();

create or replace function public.process_return_exchange_items(
 p_request_id uuid,
 p_sale_id uuid,
 p_kind text,
 p_reason_code text,
 p_lines jsonb
) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare
 v_prior public.sales_returns%rowtype;
 v_sale public.sales%rowtype;
 v_line jsonb;
 v_sale_line record;
 v_sale_line_id uuid;
 v_qty numeric;
 v_disposition text;
 v_category text;
 v_replacement_sku text;
 v_replacement_qty numeric;
 v_replacement_lines jsonb:='[]'::jsonb;
 v_line_ids uuid[]:=array[]::uuid[];
 v_payload jsonb;
 v_location_name text;
 v_receipt_no text;
 v_order_id uuid;
 v_order_result jsonb;
 v_order_no bigint;
 v_return_id uuid;
 v_refund_subtotal numeric:=0;
 v_refund_tax numeric:=0;
 v_refund_total numeric:=0;
 v_line_subtotal numeric;
 v_line_tax numeric;
 v_line_total numeric;
 v_cost_amount numeric;
 v_replacement_total numeric:=0;
 v_settlement_net numeric;
 v_result jsonb;
begin
 perform public.require_staff();
 if p_request_id is null or p_sale_id is null then raise exception 'Request ID and original sale are required';end if;
 if p_kind is null or p_kind not in('Return','Exchange') then raise exception 'Choose Return or Exchange';end if;
 if coalesce(pg_catalog.btrim(p_reason_code),'')='' then raise exception 'Return reason is required';end if;
 if p_lines is null or pg_catalog.jsonb_typeof(p_lines) is distinct from 'array'
   or pg_catalog.jsonb_array_length(p_lines)=0 then raise exception 'Select at least one item from the receipt';end if;
 if pg_catalog.jsonb_array_length(p_lines)>100 then raise exception 'Process no more than 100 receipt lines at once';end if;
 if not exists(select 1 from public.settings st where st.setting_key='return_reason_codes'
   and st.value @> pg_catalog.jsonb_build_array(p_reason_code)) then raise exception 'Unknown return reason code';end if;

 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_request_id::text,0));
 v_payload:=pg_catalog.jsonb_build_object('kind',p_kind,'sale_id',p_sale_id,'reason_code',p_reason_code,'lines',p_lines);
 select * into v_prior from public.sales_returns where request_id=p_request_id;
 if found then
  if v_prior.request_payload is distinct from v_payload then raise exception 'Request ID was already used with different return details';end if;
  if v_prior.result is null then raise exception 'Prior return request has no completed result';end if;
  return v_prior.result;
 end if;

 select * into v_sale from public.sales where id=p_sale_id for update;
 if not found or v_sale.status is distinct from 'Completed' then raise exception 'Only completed sales can be returned or exchanged';end if;
 select l.name into v_location_name from public.locations l where l.id=v_sale.location_id and l.can_sell;
 if v_location_name is null then raise exception 'The original sale location is unavailable for fulfillment';end if;
 v_receipt_no:=v_sale.receipt_no;

 for v_line in select e.value from pg_catalog.jsonb_array_elements(p_lines) e(value) loop
  if pg_catalog.jsonb_typeof(v_line) is distinct from 'object'
    or not(v_line ? 'sale_line_id') or not(v_line ? 'quantity') or not(v_line ? 'disposition') then
   raise exception 'Each selected receipt item needs a line, quantity, and disposition';
  end if;
  if pg_catalog.jsonb_typeof(v_line->'sale_line_id') is distinct from 'string'
    or pg_catalog.jsonb_typeof(v_line->'quantity') is distinct from 'number'
    or pg_catalog.jsonb_typeof(v_line->'disposition') is distinct from 'string' then
   raise exception 'Receipt item details have an invalid format';
  end if;
  v_sale_line_id:=(v_line->>'sale_line_id')::uuid;
  v_qty:=(v_line->>'quantity')::numeric;
  v_disposition:=v_line->>'disposition';
  if v_sale_line_id=any(v_line_ids) then raise exception 'A receipt item was selected more than once';end if;
  v_line_ids:=array_append(v_line_ids,v_sale_line_id);
  if v_qty::text in('NaN','Infinity','-Infinity') or v_qty<=0 or v_qty<>trunc(v_qty) then raise exception 'Return quantities must be positive whole numbers';end if;
  if v_disposition is null or v_disposition not in('Restock','Waste') then raise exception 'Disposition must be Restock or Waste';end if;

  select sl.id,sl.item_sku,sl.quantity,sl.unit_price,sl.unit_cost,i.category,
         coalesce((select sum(rl.quantity) from public.sales_return_lines rl where rl.original_sale_line_id=sl.id),0) already_returned
    into v_sale_line
    from public.sale_lines sl join public.items i on i.sku=sl.item_sku
   where sl.id=v_sale_line_id and sl.sale_id=p_sale_id;
  if not found then raise exception 'A selected item does not belong to the original receipt';end if;
  if v_qty>v_sale_line.quantity-v_sale_line.already_returned then raise exception 'Return quantity exceeds the remaining eligible quantity for %',v_sale_line.item_sku;end if;

  -- Food and beverages are always waste. Merchandise can be restocked; this
  -- includes the sticker pack whose BOM represents its packaged components.
  if v_sale_line.category<>'Merchandise' then v_disposition:='Waste';end if;
  if p_kind='Exchange' then
   if not(v_line ? 'replacement_sku') or not(v_line ? 'replacement_quantity')
     or pg_catalog.jsonb_typeof(v_line->'replacement_sku') is distinct from 'string'
     or pg_catalog.jsonb_typeof(v_line->'replacement_quantity') is distinct from 'number' then
    raise exception 'Choose a replacement item and quantity for every selected exchange item';
   end if;
   v_replacement_sku:=pg_catalog.btrim(v_line->>'replacement_sku');
   v_replacement_qty:=(v_line->>'replacement_quantity')::numeric;
   if v_replacement_sku='' or v_replacement_qty::text in('NaN','Infinity','-Infinity')
     or v_replacement_qty<=0 or v_replacement_qty<>trunc(v_replacement_qty) then
    raise exception 'Replacement items and quantities must be valid positive whole amounts';
   end if;
   if not exists(select 1 from public.items ri where ri.sku=v_replacement_sku and ri.active
     and ri.selling_price>0 and ri.category in('Pizza','Sides','Beverage','Merchandise')) then
    raise exception 'Choose an active menu or merchandise item as the replacement';
   end if;
   v_replacement_lines:=v_replacement_lines||pg_catalog.jsonb_build_array(
     pg_catalog.jsonb_build_object('sku',v_replacement_sku,'qty',v_replacement_qty));
  elsif v_line ? 'replacement_sku' or v_line ? 'replacement_quantity' then
   raise exception 'Return requests cannot include replacement items';
  end if;

  if v_sale.subtotal>0 then
   v_line_subtotal:=(v_qty*v_sale_line.unit_price)
     -((v_qty*v_sale_line.unit_price*v_sale.discount)/v_sale.subtotal);
  else v_line_subtotal:=v_qty*v_sale_line.unit_price;end if;
  if v_sale.subtotal-v_sale.discount>0 then
   v_line_tax:=(v_line_subtotal*v_sale.tax)/(v_sale.subtotal-v_sale.discount);
  else v_line_tax:=0;end if;
  if v_line_subtotal<0 or v_line_tax<0 then raise exception 'Original sale amounts cannot be allocated safely';end if;
  v_line_total:=v_line_subtotal+v_line_tax;
  v_refund_subtotal:=v_refund_subtotal+v_line_subtotal;
  v_refund_tax:=v_refund_tax+v_line_tax;
  v_refund_total:=v_refund_total+v_line_total;
 end loop;
 if p_kind='Exchange' and pg_catalog.jsonb_array_length(v_replacement_lines)=0 then raise exception 'Exchange requires at least one replacement item';end if;

 v_return_id:=pg_catalog.gen_random_uuid();
 if p_kind='Exchange' then
  v_order_id:=pg_catalog.gen_random_uuid();
  v_order_result:=public.erp_create_pickup_order(v_order_id,pg_catalog.jsonb_build_object(
   'name',pg_catalog.left('Exchange for '||v_receipt_no,60),
   'phone','',
   'location',v_location_name,
   'pickup',(pg_catalog.now()+interval '30 minutes')::text,
   'discountPct',0,
   'discountAmount',0,
   'customerId',coalesce(v_sale.customer_id::text,''),
   'lines',v_replacement_lines
  ));
  v_replacement_total:=(v_order_result->>'total')::numeric;
  v_order_no:=(v_order_result->>'orderNo')::bigint;
 end if;
 v_settlement_net:=v_replacement_total-v_refund_total;

 insert into public.sales_returns(id,request_id,request_payload,result,transaction_type,original_sale_id,
   replacement_sale_id,replacement_order_id,refund_subtotal,refund_tax,refund_total,
   replacement_total,settlement_net,created_by)
 values(v_return_id,p_request_id,v_payload,null,p_kind,p_sale_id,null,v_order_id,
   v_refund_subtotal,v_refund_tax,v_refund_total,v_replacement_total,v_settlement_net,auth.uid());

 for v_line in select e.value from pg_catalog.jsonb_array_elements(p_lines) e(value) loop
  v_sale_line_id:=(v_line->>'sale_line_id')::uuid;
  v_qty:=(v_line->>'quantity')::numeric;
  v_disposition:=v_line->>'disposition';
  select sl.item_sku,sl.unit_price,sl.unit_cost,i.category
    into v_sale_line from public.sale_lines sl join public.items i on i.sku=sl.item_sku
   where sl.id=v_sale_line_id and sl.sale_id=p_sale_id;
  if v_sale_line.category<>'Merchandise' then v_disposition:='Waste';end if;
  if v_sale.subtotal>0 then v_line_subtotal:=(v_qty*v_sale_line.unit_price)-((v_qty*v_sale_line.unit_price*v_sale.discount)/v_sale.subtotal);
  else v_line_subtotal:=v_qty*v_sale_line.unit_price;end if;
  if v_sale.subtotal-v_sale.discount>0 then v_line_tax:=(v_line_subtotal*v_sale.tax)/(v_sale.subtotal-v_sale.discount);
  else v_line_tax:=0;end if;
  v_line_total:=v_line_subtotal+v_line_tax;
  v_cost_amount:=v_qty*v_sale_line.unit_cost;
  insert into public.sales_return_lines(return_id,original_sale_id,original_sale_line_id,item_sku,quantity,
    reason_code,disposition,refund_subtotal,refund_tax,refund_total,original_unit_cost,cost_amount)
  values(v_return_id,p_sale_id,v_sale_line_id,v_sale_line.item_sku,v_qty,p_reason_code,v_disposition,
    v_line_subtotal,v_line_tax,v_line_total,v_sale_line.unit_cost,v_cost_amount);
  if v_disposition='Restock' then
   insert into public.inventory_transactions(item_sku,location_id,quantity,unit_cost,transaction_type,
     reason_code,reference_document,user_id,metadata)
   values(v_sale_line.item_sku,v_sale.location_id,v_qty,v_sale_line.unit_cost,'Return Restock',p_reason_code,
     'RETURN-'||v_return_id::text,auth.uid(),pg_catalog.jsonb_build_object('return_id',v_return_id,'sale_line_id',v_sale_line_id));
  end if;
 end loop;

 v_result:=pg_catalog.jsonb_build_object('return_id',v_return_id,'transaction_type',p_kind,
   'refund_subtotal',v_refund_subtotal,'refund_tax',v_refund_tax,'refund_total',v_refund_total,
   'replacement_total',v_replacement_total,'replacement_order_id',v_order_id,'replacement_order_no',v_order_no,
   'settlement_net',v_settlement_net,'settlement_mode','Manual/Simulated');
 update public.sales_returns set result=v_result where id=v_return_id;
 update public.sales_orders set notes='Exchange replacement for receipt '||v_receipt_no where id=v_order_id;
 return v_result;
end
$$;

revoke all on function public.process_return_exchange_items(uuid,uuid,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.process_return_exchange_items(uuid,uuid,text,text,jsonb) to authenticated;
commit;
