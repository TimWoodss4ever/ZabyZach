-- Operational workflow improvements. Additive/repeat-safe; preserves posted history and balances.
begin;
select pg_advisory_xact_lock(1179468369,120002);
do $requirements$
begin
 if to_regprocedure('public.erp_purchasing_write(uuid,text,jsonb)') is null
  or to_regprocedure('public.erp_purchasing_snapshot_with_history()') is null
  or to_regprocedure('public.erp_mark_data_change()') is null
  or to_regprocedure('public.erp_checkout_order(uuid,jsonb)') is null then
  raise exception 'Install current shared purchasing, read-cache, and customer checkout migrations before this update';
 end if;
end $requirements$;

-- oz remains a mass unit. These existing liquid ingredients already use US-gallon
-- pack factors (128); fl oz is the accurate label for the same stored volume.
-- Quantities, conversion factors, costs, BOM values, and transaction rows do not change.
alter table public.items drop constraint if exists items_base_unit_check;
alter table public.items add constraint items_base_unit_check check(base_unit in ('oz','fl oz','each')) not valid;
alter table public.items validate constraint items_base_unit_check;
update public.items set base_unit='fl oz' where sku in ('1015','1022','1024','1031','1032','1033','1034') and base_unit='oz';
alter table public.items add column if not exists erp_unit_review_note text;
update public.items set erp_unit_review_note='Existing 106 oz can conversion retained. Confirm whether this is drained/net product weight before changing the pack factor.'
 where sku in ('1002','1010','1012') and erp_unit_review_note is null;

-- An item may have multiple eligible suppliers. Legacy supplier_id remains the
-- preferred supplier for old MRP/read paths; this association table drives new POs.
create table if not exists public.erp_item_suppliers(
 item_sku text not null references public.items(sku) on delete cascade,
 supplier_id uuid not null references public.suppliers(id),
 created_at timestamptz not null default now(),
 primary key(item_sku,supplier_id)
);
insert into public.erp_item_suppliers(item_sku,supplier_id)
 select sku,supplier_id from public.items where active and supplier_id is not null
 on conflict(item_sku,supplier_id) do nothing;
alter table public.erp_item_suppliers enable row level security;
revoke all on public.erp_item_suppliers from public,anon,authenticated;
drop trigger if exists erp_item_suppliers_revision on public.erp_item_suppliers;
create trigger erp_item_suppliers_revision after insert or update or delete or truncate on public.erp_item_suppliers
 for each statement execute function public.erp_mark_data_change();

-- Freeze supplier-tax assumptions on new issued POs and receipts only. Existing rows
-- stay NULL/unchanged; supplier invoices remain inclusive of actual tax charged.
alter table public.purchase_orders add column if not exists erp_tax_rate numeric;
alter table public.erp_purchase_receipts add column if not exists erp_tax_rate numeric;
alter table public.purchase_orders drop constraint if exists purchase_orders_erp_tax_rate_check;
alter table public.purchase_orders add constraint purchase_orders_erp_tax_rate_check check(erp_tax_rate is null or erp_tax_rate between 0 and 1) not valid;
alter table public.purchase_orders validate constraint purchase_orders_erp_tax_rate_check;
alter table public.erp_purchase_receipts drop constraint if exists erp_purchase_receipts_tax_rate_check;
alter table public.erp_purchase_receipts add constraint erp_purchase_receipts_tax_rate_check check(erp_tax_rate is null or erp_tax_rate between 0 and 1) not valid;
alter table public.erp_purchase_receipts validate constraint erp_purchase_receipts_tax_rate_check;

-- A quote can only be issued by the authenticated routing Edge Function. It is
-- bound to that user/address/store and expires quickly; clients cannot mint one.
create table if not exists public.erp_delivery_route_quotes(
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null references auth.users(id),
 location_name text not null check(location_name in ('Provo Campus Store','Orem Store')),
 delivery_address text not null check(length(trim(delivery_address)) between 8 and 240),
 one_way_minutes integer not null check(one_way_minutes between 1 and 20),
 distance_miles numeric not null check(distance_miles>0 and distance_miles<=100),
 created_at timestamptz not null default now(),
 expires_at timestamptz not null,
 request_id uuid,
 used_at timestamptz
);
create index if not exists erp_delivery_route_quotes_user_expiry_idx on public.erp_delivery_route_quotes(user_id,expires_at desc);
alter table public.erp_delivery_route_quotes enable row level security;
revoke all on public.erp_delivery_route_quotes from public,anon,authenticated;

-- Keep the shared snapshot shape and existing daily usage calculation, then add
-- supplier associations and the same server sales-tax setting used by checkout.
create or replace function public.erp_purchasing_snapshot_with_history() returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare result jsonb;items_value jsonb;rate numeric;
begin
 result:=public.erp_purchasing_snapshot();
 select coalesce((value#>>'{}')::numeric,.0725) into rate from public.settings where setting_key='sales_tax_rate';
 rate:=coalesce(rate,.0725);
 select coalesce(jsonb_agg(jsonb_set(entry,'{supplier_ids}',coalesce((
   select jsonb_agg(x.supplier_id::text order by x.created_at,x.supplier_id) from public.erp_item_suppliers x where x.item_sku=entry->>'sku'
  ),'[]'::jsonb),true) order by entry->>'sku'),'[]'::jsonb)
 into items_value from jsonb_array_elements(coalesce(result->'items','[]'::jsonb)) entry;
 return result||jsonb_build_object(
  'items',items_value,'supplierTaxRate',rate,
  'dailyUsage',coalesce((select jsonb_object_agg(u.item_sku,u.daily) from(
   select h.item_sku,sum(h.daily) daily from public.erp_history_usage((now() at time zone 'America/Denver')::date-179,(now() at time zone 'America/Denver')::date) h group by h.item_sku
  )u),'{}'::jsonb));
end $$;

-- Extend the existing manager write gateway with supplier associations and server-side
-- tax. Exact-source checks make deployment fail closed if a newer branch changed it.
do $patch$
declare definition text;needle text;replacement text;hits integer;
begin
 definition:=pg_get_functiondef('public.erp_purchasing_write(uuid,text,jsonb)'::regprocedure);
 -- The inserted action branch carries this marker; skip the source rewrites on rerun.
 if position('-- operational-workflows-v1' in definition)=0 then
 needle:='update public.items set supplier_id=supplier_id,lead_days=(select quoted_lead_days from public.suppliers where id=supplier_id) where sku=it.sku;';
 replacement:=needle||E'\n  insert into public.erp_item_suppliers(item_sku,supplier_id) values(it.sku,supplier_id) on conflict do nothing;';
 if position(needle in definition)=0 then raise exception 'Purchasing supplier assignment source changed; review before installing';end if;
 definition:=replace(definition,needle,replacement);
 needle:=' when ''create_orders'' then';
 replacement:=$add$ when 'assign_suppliers' then -- operational-workflows-v1
  select * into it from public.items where sku=p_payload->>'sku' and active for update;
  if not found or exists(select 1 from public.bom_lines where parent_sku=it.sku) then raise exception 'Choose an active purchased item';end if;
  if jsonb_typeof(p_payload->'supplierIds') is distinct from 'array' then raise exception 'Choose zero or more active suppliers';end if;
  if jsonb_array_length(p_payload->'supplierIds')>100 then raise exception 'Choose zero or more active suppliers';end if;
  if exists(select 1 from jsonb_array_elements_text(p_payload->'supplierIds') as ids(value) group by value having count(*)>1)
   or exists(select 1 from jsonb_array_elements_text(p_payload->'supplierIds') as ids(value) where not exists(select 1 from public.suppliers s where s.id=value::uuid and s.erp_active)) then raise exception 'Choose only unique active suppliers';end if;
  before_value:=to_jsonb(it);
  delete from public.erp_item_suppliers where item_sku=it.sku;
  insert into public.erp_item_suppliers(item_sku,supplier_id) select it.sku,x::uuid from jsonb_array_elements_text(p_payload->'supplierIds') ids(x);
  supplier_id:=nullif(p_payload->'supplierIds'->>0,'')::uuid;
  update public.items set supplier_id=supplier_id,lead_days=coalesce((select quoted_lead_days from public.suppliers where id=supplier_id),0) where sku=it.sku;
  result:=jsonb_build_object('sku',it.sku,'supplierIds',p_payload->'supplierIds');
 when 'create_orders' then$add$;
 if position(needle in definition)=0 then raise exception 'Purchasing create-order source changed; review before installing';end if;
 definition:=replace(definition,needle,replacement);
 needle:='if not found or it.supplier_id is distinct from supplier_id or exists(select 1 from public.bom_lines where parent_sku=it.sku) then raise exception ''Item is not a purchased item assigned to this supplier''; end if;';
 replacement:='if not found or not exists(select 1 from public.erp_item_suppliers eis where eis.item_sku=it.sku and eis.supplier_id=supplier_id) or exists(select 1 from public.bom_lines where parent_sku=it.sku) then raise exception ''Item is not a purchased item associated with this supplier''; end if;';
 if position(needle in definition)=0 then raise exception 'Purchase-order supplier eligibility source changed; review before installing';end if;
 definition:=replace(definition,needle,replacement);
 needle:='insert into public.purchase_orders(id,po_no,supplier_id,ship_to_location_id,ordered_at,expected_at,status,created_by,erp_quoted_lead_days,erp_payment_terms_days,erp_notes)';
 replacement:='insert into public.purchase_orders(id,po_no,supplier_id,ship_to_location_id,ordered_at,expected_at,status,created_by,erp_quoted_lead_days,erp_payment_terms_days,erp_notes,erp_tax_rate)';
 if position(needle in definition)=0 then raise exception 'Purchase-order insert source changed; review before installing';end if;
 definition:=replace(definition,needle,replacement);
 needle:=$n1$case when (order_input->>'send')::boolean then 'Order Sent' else 'Draft' end,auth.uid(),supplier.quoted_lead_days,supplier.payment_terms_days,coalesce(order_input->>'notes',''));$n1$;
 replacement:=$r1$case when (order_input->>'send')::boolean then 'Order Sent' else 'Draft' end,auth.uid(),supplier.quoted_lead_days,supplier.payment_terms_days,coalesce(order_input->>'notes',''),case when (order_input->>'send')::boolean then coalesce((select (value#>>'{}')::numeric from public.settings where setting_key='sales_tax_rate'),.0725) else null end);$r1$;
 if position(needle in definition)=0 then raise exception 'Purchase-order tax insert source changed; review before installing';end if;
 definition:=replace(definition,needle,replacement);
 needle:=$n2$erp_payment_terms_days=supplier.payment_terms_days,erp_revision=erp_revision+1 where id=resource;$n2$;
 replacement:=$r2$erp_payment_terms_days=supplier.payment_terms_days,erp_tax_rate=coalesce(erp_tax_rate,(select coalesce((value#>>'{}')::numeric,.0725) from public.settings where setting_key='sales_tax_rate'),.0725),erp_revision=erp_revision+1 where id=resource;$r2$;
 if position(needle in definition)=0 then raise exception 'Purchase-order issue source changed; review before installing';end if;
 definition:=replace(definition,needle,replacement);
 needle:=$n3$tax:=round(public.erp_purchase_number(p_payload,'tax',0,1000000000000),2);
   receipt:=gen_random_uuid();$n3$;
 replacement:=$r3$tax:=0; -- tax is calculated below from actual delivered goods and the PO's frozen rate
   receipt:=gen_random_uuid();$r3$;
 if position(needle in definition)=0 then raise exception 'Receipt-tax input source changed; review before installing';end if;
 definition:=replace(definition,needle,replacement);
 needle:=$n4$if not exists(select 1 from public.erp_purchase_receipt_lines where receipt_id=receipt) then raise exception 'Enter a positive quantity on at least one line'; end if;
   if round(amount,2)+tax>1000000000000 then$n4$;
 replacement:=$r4$if not exists(select 1 from public.erp_purchase_receipt_lines where receipt_id=receipt) then raise exception 'Enter a positive quantity on at least one line'; end if;
   select coalesce(sum(rl.quantity_purchase*rl.unit_price_purchase),0) into have from public.erp_purchase_receipt_lines rl join public.erp_purchase_receipts r on r.id=rl.receipt_id where r.purchase_order_id=resource and r.id<>receipt;
   select coalesce(sum(r.tax_amount),0) into cost from public.erp_purchase_receipts r where r.purchase_order_id=resource and r.id<>receipt;
   tax:=round((have+amount)*coalesce(po.erp_tax_rate,0),2)-cost;
   update public.erp_purchase_receipts set tax_amount=tax,erp_tax_rate=po.erp_tax_rate where id=receipt;
   if round(amount,2)+tax>1000000000000 then$r4$;
 if position(needle in definition)=0 then raise exception 'Receipt invoice source changed; review before installing';end if;
 definition:=replace(definition,needle,replacement);
 end if;
 execute definition;
end $patch$;

-- A fresh, manager-scoped quote must be checked again by the checkout RPC.
create or replace function public.erp_checkout_delivery_order(p_request uuid,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
declare answer jsonb;address text;location_name text;quote_id uuid;route public.erp_delivery_route_quotes%rowtype;
 fee numeric;eta_min integer;eta_max integer;existing_fee numeric;existing_type text;new_total numeric;
begin
 if auth.uid() is null or public.current_role() is distinct from 'Customer' then raise exception 'Customer role required' using errcode='42501';end if;
 if p_request is null or p_payload is null then raise exception 'Request and delivery details are required';end if;
 address:=trim(coalesce(p_payload->>'deliveryAddress',''));location_name:=trim(coalesce(p_payload->>'location',''));
 begin quote_id:=(p_payload->>'routeQuoteId')::uuid;exception when others then raise exception 'Recheck the driving route before placing this delivery order';end;
 if length(address) not between 8 and 240 then raise exception 'Enter a complete delivery address';end if;
 select * into route from public.erp_delivery_route_quotes where id=quote_id for update;
 if not found or route.user_id<>auth.uid() or route.delivery_address<>address or route.location_name<>location_name then raise exception 'This driving quote does not match the delivery address or selected store. Check the route again.';end if;
 if route.expires_at<=clock_timestamp() and route.request_id is distinct from p_request then raise exception 'Your delivery estimate expired. Check the route again before placing the order.';end if;
 if route.request_id is not null and route.request_id<>p_request then raise exception 'This delivery quote was already used. Check the route again.';end if;
 fee:=round(route.one_way_minutes*1.0,2); -- 20-minute outbound drive + equal return drive at $0.50/minute
 eta_min:=coalesce((p_payload->>'etaMin')::integer,0);eta_max:=coalesce((p_payload->>'etaMax')::integer,0);
 if eta_min<route.one_way_minutes or eta_max<eta_min or eta_max>360 then raise exception 'Refresh the delivery estimate before placing this order';end if;
 if (p_payload->>'deliveryFee')::numeric is distinct from fee then raise exception 'The delivery estimate changed. Check the route again.';end if;
 perform pg_advisory_xact_lock(hashtextextended(p_request::text,0));
 answer:=public.erp_checkout_order(p_request,p_payload);
 select erp_delivery_fee,erp_fulfillment_type into existing_fee,existing_type from public.sales_orders where id=p_request and created_by=auth.uid() for update;
 if not found then raise exception 'The saved order could not be found';end if;
 if existing_type='pickup' then
  update public.sales_orders set erp_fulfillment_type='delivery',erp_delivery_address=address,erp_delivery_fee=fee,
   erp_delivery_one_way_minutes=route.one_way_minutes,erp_delivery_distance_miles=route.distance_miles,
   erp_delivery_eta_min=eta_min,erp_delivery_eta_max=eta_max,erp_quote_total=coalesce(erp_quote_total,0)+fee
   where id=p_request and created_by=auth.uid();
  new_total:=coalesce((answer->>'total')::numeric,0)+fee;
 else
  if existing_fee<>fee then raise exception 'The saved delivery quote does not match this request';end if;
  new_total:=coalesce((answer->>'total')::numeric,0)+fee;
 end if;
 update public.erp_delivery_route_quotes set request_id=p_request,used_at=coalesce(used_at,clock_timestamp()) where id=quote_id;
 return answer||jsonb_build_object('total',new_total,'fulfillmentType','delivery','deliveryAddress',address,
  'deliveryFee',fee,'oneWayMinutes',route.one_way_minutes,'distanceMiles',route.distance_miles,'etaMin',eta_min,'etaMax',eta_max);
end $$;
revoke all on function public.erp_checkout_delivery_order(uuid,jsonb) from public,anon;
grant execute on function public.erp_checkout_delivery_order(uuid,jsonb) to authenticated;

notify pgrst,'reload schema';
commit;
select 'SUCCESS: units, supplier links, PO tax, and server-bound delivery route checks are installed.' as result;
