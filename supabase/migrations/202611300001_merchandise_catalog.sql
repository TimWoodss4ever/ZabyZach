-- Za by Zach merchandise catalog, supplier, opening inventory, and flat-rate shipping.
-- Safe to re-run: catalog rows are upserted and opening balances are marker-guarded.
begin;
select pg_advisory_xact_lock(1179468369,300001);

do $$begin
 if to_regprocedure('public.erp_customer_availability(text)') is null
   or to_regprocedure('public.erp_checkout_order(uuid,jsonb)') is null
   or to_regprocedure('public.erp_customer_delivery_load(text)') is null
   or not exists(select 1 from information_schema.columns where table_schema='public' and table_name='sales_orders' and column_name='erp_quote_total') then
  raise exception 'Apply the current customer availability and delivery migrations before the merchandise update';
 end if;
end $$;

insert into public.suppliers(name,contact_name,phone,email,quoted_lead_days,payment_terms_days)
values('Customshirt Co.','Mr. Tim Woodss',null,'Timwoodss4ever@gmail.com',0,30)
on conflict(name) do update set contact_name=excluded.contact_name,phone=null,email=excluded.email;

with supplier as (select id from public.suppliers where name='Customshirt Co.')
insert into public.items(sku,name,category,barcode,base_unit,purchase_unit,conversion_factor,unit_cost,selling_price,shelf_life_days,supplier_id,lead_days,active)
select v.sku,v.name,'Merchandise',v.barcode,'each',v.purchase_unit,1,v.unit_cost,v.selling_price,null,supplier.id,0,true
from supplier cross join (values
 ('3000','Za by Zach sticker (individual)','ZBZ-3000','individual sticker',0.004::numeric,0::numeric),
 ('3001','Za by Zach sticker pack (3)','ZBZ-3001','3-sticker pack',0.012::numeric,3::numeric),
 ('3101','Za by Zach T-shirt — S','ZBZ-3101','each',0.20::numeric,15::numeric),
 ('3102','Za by Zach T-shirt — M','ZBZ-3102','each',0.20::numeric,15::numeric),
 ('3103','Za by Zach T-shirt — L','ZBZ-3103','each',0.20::numeric,15::numeric),
 ('3104','Za by Zach T-shirt — XL','ZBZ-3104','each',0.20::numeric,15::numeric),
 ('3105','Za by Zach T-shirt — XXL','ZBZ-3105','each',0.20::numeric,15::numeric)
) as v(sku,name,barcode,purchase_unit,unit_cost,selling_price)
on conflict(sku) do update set name=excluded.name,category=excluded.category,barcode=excluded.barcode,
 base_unit=excluded.base_unit,purchase_unit=excluded.purchase_unit,conversion_factor=excluded.conversion_factor,
 selling_price=excluded.selling_price,supplier_id=excluded.supplier_id,
 lead_days=excluded.lead_days,active=true;

insert into public.bom_lines(parent_sku,component_sku,quantity)
values('3001','3000',3)
on conflict(parent_sku,component_sku) do update set quantity=excluded.quantity;

-- Opening stock: 10 shirts in each of five sizes (50 total) and 50 individual stickers,
-- all at Provo Campus Store. Pack stock is derived from its 3-sticker bill of material.
insert into public.inventory_transactions(item_sku,location_id,quantity,unit_cost,transaction_type,reason_code,reference_document,metadata)
select v.sku,l.id,v.quantity,v.unit_cost,'Receipt','Opening stock','MERCH-OPENING-STOCK-V1',jsonb_build_object('erp_merch_seed','v1')
from (values
 ('3000',50::numeric,0.004::numeric),('3101',10::numeric,0.20::numeric),('3102',10::numeric,0.20::numeric),
 ('3103',10::numeric,0.20::numeric),('3104',10::numeric,0.20::numeric),('3105',10::numeric,0.20::numeric)
) as v(sku,quantity,unit_cost)
join public.locations l on l.name='Provo Campus Store'
where not exists(select 1 from public.inventory_transactions t where t.item_sku=v.sku and t.location_id=l.id and t.metadata @> '{"erp_merch_seed":"v1"}'::jsonb);

-- Keep the existing vetted availability logic while adding merchandise to its sellable categories.
do $availability$
declare fn regprocedure:=to_regprocedure('public.erp_customer_availability(text)');body text;original text:='i.category in(''Pizza'',''Sides'',''Beverage'')';replacement text:='i.category in(''Pizza'',''Sides'',''Beverage'',''Merchandise'')';
begin
 body:=pg_get_functiondef(fn);
 if position(replacement in body)>0 then return;end if;
 if position(original in body)=0 then raise exception 'Customer availability category guard changed; no function was modified';end if;
 body:=replace(body,original,replacement);
 execute body;
end $availability$;

-- The pre-existing delivery fields also hold merchandise shipment addresses and fees.
alter table public.sales_orders drop constraint if exists sales_orders_delivery_details_check;
alter table public.sales_orders add constraint sales_orders_delivery_details_check check (
 (erp_fulfillment_type='pickup' and erp_delivery_address is null and erp_delivery_fee=0)
 or (erp_fulfillment_type='delivery' and length(trim(coalesce(erp_delivery_address,''))) between 8 and 240
     and erp_delivery_fee>=0 and erp_delivery_one_way_minutes between 1 and 20
     and erp_delivery_distance_miles>0 and erp_delivery_eta_min>=erp_delivery_one_way_minutes
     and erp_delivery_eta_max>=erp_delivery_eta_min)
 or (erp_fulfillment_type='shipping' and length(trim(coalesce(erp_delivery_address,''))) between 8 and 240
     and erp_delivery_fee=10 and erp_delivery_one_way_minutes is null and erp_delivery_distance_miles is null
     and erp_delivery_eta_min is null and erp_delivery_eta_max is null)
 or (erp_fulfillment_type='counter' and erp_delivery_address is null and erp_delivery_fee=0)
);

create or replace function public.erp_checkout_merch_shipping(p_request uuid,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
declare answer jsonb;address text;line jsonb;it public.items%rowtype;existing_type text;existing_address text;existing_fee numeric;
begin
 if auth.uid() is null or public.current_role() is distinct from 'Customer' then
  raise exception 'Customer role required' using errcode='42501';
 end if;
 if p_request is null or p_payload is null then
  raise exception 'Add merchandise before choosing shipping';
 end if;
 if jsonb_typeof(p_payload->'lines') is distinct from 'array' then raise exception 'Add merchandise before choosing shipping';end if;
 if jsonb_array_length(p_payload->'lines')=0 then raise exception 'Add merchandise before choosing shipping';end if;
 address:=trim(coalesce(p_payload->>'shippingAddress',''));
 if length(address) not between 8 and 240 then raise exception 'Enter a complete shipping address';end if;
 if jsonb_typeof(p_payload->'shippingAddressParts') is distinct from 'object'
   or length(trim(coalesce(p_payload#>>'{shippingAddressParts,street}','')))=0
   or length(trim(coalesce(p_payload#>>'{shippingAddressParts,city}','')))=0
   or length(trim(coalesce(p_payload#>>'{shippingAddressParts,state}','')))=0
   or length(trim(coalesce(p_payload#>>'{shippingAddressParts,postalCode}','')))=0 then
  raise exception 'Enter the complete street, city, state, and ZIP shipping address';
 end if;
 if p_payload->>'fulfillmentType' is distinct from 'shipping' then raise exception 'Refresh the shipping choice before placing this order';end if;
 for line in select * from jsonb_array_elements(p_payload->'lines') loop
  select * into it from public.items where sku=line->>'sku' and active and selling_price>0;
  if not found or it.category<>'Merchandise' then raise exception 'Shipping is available only for merchandise-only orders';end if;
 end loop;

 -- Reuse the existing validated, idempotent customer checkout and frozen price quote.
 answer:=public.erp_checkout_order(p_request,p_payload);
 select erp_fulfillment_type,erp_delivery_address,erp_delivery_fee into existing_type,existing_address,existing_fee
 from public.sales_orders where id=p_request and created_by=auth.uid() for update;
 if not found then raise exception 'The saved merchandise order could not be found';end if;
 if existing_type='pickup' then
  update public.sales_orders set erp_fulfillment_type='shipping',erp_delivery_address=address,
   erp_delivery_fee=10,erp_quote_total=coalesce(erp_quote_total,0)+10
   where id=p_request and created_by=auth.uid();
 elsif existing_type='shipping' then
  if existing_fee<>10 or existing_address is distinct from address then raise exception 'The saved shipping details do not match this request';end if;
 else raise exception 'This request was already saved with another fulfillment method';
 end if;
 return answer||jsonb_build_object('total',coalesce((answer->>'total')::numeric,0)+10,
  'fulfillmentType','shipping','shippingAddress',address,'deliveryFee',10);
end $$;

revoke all on function public.erp_checkout_merch_shipping(uuid,jsonb) from public,anon;
grant execute on function public.erp_checkout_merch_shipping(uuid,jsonb) to authenticated;

-- Recognize the flat shipping charge as revenue when the merch order is prepared.
-- It runs once on the first linked sale and does not change inventory cost.
create or replace function public.erp_merch_shipping_revenue_post() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if old.erp_sale_id is null and new.erp_sale_id is not null and new.erp_fulfillment_type='shipping' and new.erp_delivery_fee=10 then
  update public.sales set subtotal=subtotal+10,total=total+10 where id=new.erp_sale_id and status='Completed';
 end if;
 return new;
end $$;
drop trigger if exists erp_merch_shipping_revenue_post on public.sales_orders;
create trigger erp_merch_shipping_revenue_post after update of erp_sale_id on public.sales_orders
for each row execute function public.erp_merch_shipping_revenue_post();
revoke all on function public.erp_merch_shipping_revenue_post() from public,anon,authenticated;
commit;
