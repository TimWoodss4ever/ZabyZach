-- Validated POS recipe customization. The browser sends only requested changes;
-- this RPC recalculates price, cost, inventory usage, rewards and tax on the server.
begin;

alter table public.sale_lines
  add column if not exists erp_customization jsonb not null default '{}'::jsonb;
alter table public.sale_lines drop constraint if exists sale_lines_erp_customization_object_check;
alter table public.sale_lines add constraint sale_lines_erp_customization_object_check
  check(jsonb_typeof(erp_customization)='object');

create or replace function public.erp_pos_customize(p_sku text,p_sauce text,p_adjustments jsonb)
returns jsonb
language plpgsql stable security definer set search_path=pg_catalog,public as $$
declare
 v_item public.items%rowtype;
 v_recipe jsonb:='{}'::jsonb;
 v_input jsonb:=coalesce(p_adjustments,'{}'::jsonb);
 v_adjustments jsonb:='{}'::jsonb;
 v_modifiers jsonb:='[]'::jsonb;
 v_customization jsonb:='{}'::jsonb;
 v_sauce text:=nullif(btrim(p_sauce),'');
 v_original_sauce text;
 v_sauce_qty numeric:=6;
 v_pair record;
 v_name text;
 v_base numeric;
 v_change numeric;
 v_new numeric;
 v_portion numeric;
 v_charge numeric;
 v_extra numeric:=0;
 v_cost numeric;
begin
 select * into v_item from public.items where sku=p_sku and active and selling_price>0;
 if not found then raise exception 'Unknown or inactive sellable item'; end if;
 if jsonb_typeof(v_input)<>'object' or jsonb_object_length(v_input)>24 then
  raise exception 'Customization must be an ingredient selection object';
 end if;
 select coalesce(jsonb_object_agg(b.component_sku,b.quantity),'{}'::jsonb)
 into v_recipe from public.bom_lines b where b.parent_sku=p_sku;

 if v_sauce is not null then
  if v_item.category<>'Pizza' or v_sauce not in('1002','1015','1031','1032','1033','1034') then
   raise exception 'Choose a valid pizza sauce';
  end if;
  select key,(value #>> '{}')::numeric into v_original_sauce,v_sauce_qty
  from jsonb_each(v_recipe)
  where key in('1002','1015','1031','1032','1033','1034')
  order by key limit 1;
  v_sauce_qty:=coalesce(v_sauce_qty,6);
  v_recipe:=v_recipe-ARRAY['1002','1015','1031','1032','1033','1034'];
  v_recipe:=jsonb_set(v_recipe,ARRAY[v_sauce],to_jsonb(v_sauce_qty),true);
  if v_original_sauce is distinct from v_sauce then
   select name into v_name from public.items where sku=v_sauce and active;
   if not found then raise exception 'Selected sauce is unavailable'; end if;
   v_modifiers:=v_modifiers||jsonb_build_array('Sauce: '||v_name);
  end if;
 end if;

 for v_pair in select key,value from jsonb_each(v_input) loop
  if v_pair.key not in('1002','1003','1004','1005','1006','1007','1008','1009','1010','1011','1012','1013','1014','1015','1016','1031','1032','1033','1034') then
   raise exception 'This ingredient cannot be customized';
  end if;
  if jsonb_typeof(v_pair.value) not in('number','string') or (v_pair.value #>> '{}') !~ '^-?[0-9]+([.][0-9]+)?$' then
   raise exception 'Ingredient changes must be numeric';
  end if;
  v_change:=(v_pair.value #>> '{}')::numeric;
  if v_change=0 then continue; end if;
  select name into v_name from public.items where sku=v_pair.key and active;
  if not found then raise exception 'Selected ingredient is unavailable'; end if;
  v_base:=coalesce((v_recipe->>v_pair.key)::numeric,0);
  v_portion:=case v_pair.key when '1004' then .5 when '1016' then 1 else 2 end;
  v_charge:=case v_pair.key when '1003' then 1.5 else 1 end;
  if v_change < -v_base or v_change > v_portion*2 then
   raise exception 'Invalid quantity for %',v_name;
  end if;
  v_new:=v_base+v_change;
  if v_new<=0 then v_recipe:=v_recipe-v_pair.key;
  else v_recipe:=jsonb_set(v_recipe,ARRAY[v_pair.key],to_jsonb(v_new),true); end if;
  v_adjustments:=v_adjustments||jsonb_build_object(v_pair.key,v_change);
  if v_change>0 then
   v_extra:=v_extra+(v_change/v_portion)*v_charge;
   v_modifiers:=v_modifiers||jsonb_build_array('Add '||v_change||' oz '||v_name);
  else
   v_modifiers:=v_modifiers||jsonb_build_array('No '||v_name);
  end if;
 end loop;

 if (v_sauce is not null or jsonb_object_length(v_input)>0) and jsonb_object_length(v_recipe)=0 then
  raise exception 'Only recipe items can be customized';
 end if;
 select coalesce(sum((x.value #>> '{}')::numeric*i.unit_cost),0)
 into v_cost
 from jsonb_each(v_recipe) x join public.items i on i.sku=x.key;
 if jsonb_object_length(v_recipe)=0 then v_cost:=v_item.unit_cost; end if;
 if v_sauce is not null or jsonb_object_length(v_adjustments)>0 then
  v_customization:=jsonb_build_object('sauceSku',v_sauce,'adjustments',v_adjustments,'modifiers',v_modifiers);
 end if;
 return jsonb_build_object(
  'recipe',v_recipe,
  'unit_price',round(v_item.selling_price+v_extra,2),
  'unit_cost',v_cost,
  'customization',v_customization,
  'modifiers',v_modifiers
 );
end $$;
revoke all on function public.erp_pos_customize(text,text,jsonb) from public,anon,authenticated;

create or replace function public.erp_pos_sale(p_request uuid,p_location uuid,p_lines jsonb,
 p_discount_percent numeric,p_phone text,p_name text,p_redeem boolean,p_payment_method text)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
declare
 v_payload jsonb:=jsonb_build_object('location',p_location,'lines',p_lines,'discount',p_discount_percent,
   'phone',p_phone,'name',p_name,'redeem',p_redeem,'paymentMethod',coalesce(p_payment_method,'Cash'));
 v_prior public.erp_pos_requests%rowtype;
 v_customer jsonb;
 v_customer_id uuid;
 v_sale uuid:=gen_random_uuid();
 v_receipt text;
 v_result jsonb;
 v_lines_result jsonb:='[]'::jsonb;
 v_line jsonb;
 v_custom jsonb;
 v_recipe jsonb;
 v_sku text;
 v_qty numeric;
 v_price numeric;
 v_cost numeric;
 v_subtotal numeric:=0;
 v_discount numeric:=0;
 v_tax numeric:=0;
 v_total numeric:=0;
 v_tax_rate numeric:=.0725;
 v_rewards_credit numeric:=0;
 v_rewards_earned integer:=0;
 v_component record;
 v_need numeric;
 v_have numeric;
 v_line_id uuid;
begin
 if auth.uid() is null or coalesce(public.current_role(),'') not in('Manager','Cashier') then
  raise exception 'Manager or Cashier role required' using errcode='42501';
 end if;
 if coalesce(p_payment_method,'Cash') not in('Cash','Card (simulated)') then raise exception 'Choose Cash or Card'; end if;
 if p_request is null then raise exception 'A checkout request ID is required'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_request::text,714));
 select * into v_prior from public.erp_pos_requests where request_id=p_request;
 if found then
  if v_prior.user_id<>auth.uid()
   or(v_prior.payload<>v_payload and not(coalesce(p_payment_method,'Cash')='Cash' and v_prior.payload=v_payload-'paymentMethod')) then
   raise exception 'Checkout request does not match the saved sale';
  end if;
  return v_prior.result||jsonb_build_object('payment_method',coalesce(p_payment_method,'Cash'));
 end if;
 if p_discount_percent is null or p_discount_percent::text in('NaN','Infinity','-Infinity')
   or p_discount_percent not between 0 and 100 then raise exception 'Discount must be between 0 and 100'; end if;
 if p_lines is null or jsonb_typeof(p_lines)<>'array' or jsonb_array_length(p_lines)=0 or jsonb_array_length(p_lines)>100 then
  raise exception 'Add between 1 and 100 sale lines';
 end if;
 if not exists(select 1 from public.locations where id=p_location and can_sell) then raise exception 'Select a selling location'; end if;

 -- Validate every requested change and calculate the reward threshold from the
 -- server-authoritative customized prices before touching stock.
 for v_line in select value from jsonb_array_elements(p_lines) loop
  if jsonb_typeof(v_line)<>'object' or coalesce(v_line->>'sku','')='' or coalesce(v_line->>'qty','') !~ '^[0-9]+$' then
   raise exception 'Enter a sellable item and a positive whole quantity';
  end if;
  v_sku:=v_line->>'sku';
  v_qty:=(v_line->>'qty')::numeric;
  if v_qty<=0 or v_qty>999 then raise exception 'Quantity must be between 1 and 999'; end if;
  v_custom:=public.erp_pos_customize(v_sku,v_line->>'sauceSku',v_line->'adjustments');
  v_subtotal:=v_subtotal+v_qty*(v_custom->>'unit_price')::numeric;
 end loop;

 -- Lock sold products and every component that can be consumed by their recipes
 -- so two POS checkouts cannot both spend the same recorded stock.
 perform i.sku from public.items i
 where i.sku in(
  select x.sku from jsonb_to_recordset(p_lines) as x(sku text)
  union
  select b.component_sku from jsonb_to_recordset(p_lines) as x(sku text)
   join public.bom_lines b on b.parent_sku=x.sku
  union
  select lines.value->>'sauceSku' from jsonb_array_elements(p_lines) as lines(value)
  union
  select changes.key from jsonb_array_elements(p_lines) as lines(value)
   cross join lateral jsonb_each(coalesce(lines.value->'adjustments','{}'::jsonb)) as changes
 )
 order by i.sku for update;

 -- Recalculate totals after the locks are held so a concurrent price or stock
 -- change cannot make the displayed quote differ from the posted sale.
 v_subtotal:=0;
 for v_line in select value from jsonb_array_elements(p_lines) loop
  v_custom:=public.erp_pos_customize(v_line->>'sku',v_line->>'sauceSku',v_line->'adjustments');
  v_subtotal:=v_subtotal+(v_line->>'qty')::numeric*(v_custom->>'unit_price')::numeric;
 end loop;

 if nullif(btrim(p_phone),'') is not null then
  v_customer:=public.erp_pos_customer(p_phone,coalesce(nullif(btrim(p_name),''),(public.erp_pos_customer(p_phone)->>'name')));
  if v_customer is null or not(v_customer->>'enrolled')::boolean then raise exception 'Enter a name to enroll this rewards customer'; end if;
  v_customer_id:=(v_customer->>'id')::uuid;
 elsif p_redeem then
  raise exception 'Select a rewards customer before redeeming';
 end if;
 if p_redeem then
  if public.erp_rewards_balance(v_customer_id)<100 then raise exception 'This customer needs 100 points to redeem'; end if;
  if v_subtotal*(1-p_discount_percent/100)<5 then raise exception 'At least $5 after other discounts is required'; end if;
  v_rewards_credit:=5;
 end if;
 select coalesce((value#>>'{}')::numeric,.0725) into v_tax_rate from public.settings where setting_key='sales_tax_rate';
 v_tax_rate:=coalesce(v_tax_rate,.0725);
 v_receipt:='Order '||nextval('public.sales_order_number_seq');

 insert into public.sales(id,receipt_no,location_id,customer_id,subtotal,discount,tax,total,cogs,created_by,payment_method)
 values(v_sale,v_receipt,p_location,v_customer_id,0,0,0,0,0,auth.uid(),coalesce(p_payment_method,'Cash'));

 for v_line in select value from jsonb_array_elements(p_lines) with ordinality as x(value,ordinal) order by ordinal loop
  v_sku:=v_line->>'sku';
  v_qty:=(v_line->>'qty')::numeric;
  v_custom:=public.erp_pos_customize(v_sku,v_line->>'sauceSku',v_line->'adjustments');
  v_recipe:=v_custom->'recipe';
  v_price:=(v_custom->>'unit_price')::numeric;
  v_cost:=(v_custom->>'unit_cost')::numeric;

  insert into public.sale_lines(sale_id,item_sku,quantity,unit_price,unit_cost,erp_customization)
  values(v_sale,v_sku,v_qty,v_price,v_cost,v_custom->'customization') returning id into v_line_id;

  if jsonb_object_length(v_recipe)>0 then
   for v_component in select key,(value #>> '{}')::numeric quantity from jsonb_each(v_recipe) order by key loop
    v_need:=v_component.quantity*v_qty;
    select coalesce(sum(quantity),0) into v_have from public.inventory_transactions
     where item_sku=v_component.key and location_id=p_location;
    if v_have+0.000001<v_need then
     raise exception 'Insufficient % at selected location (need %, have %)',v_component.key,v_need,v_have;
    end if;
    insert into public.inventory_transactions(item_sku,location_id,quantity,unit_cost,transaction_type,reference_document,user_id,metadata)
    select v_component.key,p_location,-v_need,i.unit_cost,'Sale',v_receipt,auth.uid(),
     jsonb_build_object('sale_id',v_sale,'sale_line_id',v_line_id,'menu_item_sku',v_sku,'customization',v_custom->'customization')
    from public.items i where i.sku=v_component.key;
   end loop;
  else
   select coalesce(sum(quantity),0) into v_have from public.inventory_transactions where item_sku=v_sku and location_id=p_location;
   if v_have+0.000001<v_qty then raise exception 'Insufficient % at selected location',v_sku; end if;
   insert into public.inventory_transactions(item_sku,location_id,quantity,unit_cost,transaction_type,reference_document,user_id,metadata)
   select v_sku,p_location,-v_qty,i.unit_cost,'Sale',v_receipt,auth.uid(),
    jsonb_build_object('sale_id',v_sale,'sale_line_id',v_line_id,'menu_item_sku',v_sku,'customization',v_custom->'customization')
   from public.items i where i.sku=v_sku;
  end if;
  v_lines_result:=v_lines_result||jsonb_build_array(jsonb_build_object(
   'sku',v_sku,'qty',v_qty,'unit_price',v_price,'unit_cost',v_cost,
   'customization',v_custom->'customization','modifiers',v_custom->'modifiers'));
  v_cost:=v_cost*v_qty;
  update public.sales set cogs=cogs+v_cost where id=v_sale;
 end loop;

 v_discount:=v_subtotal*p_discount_percent/100+v_rewards_credit;
 v_tax:=(v_subtotal-v_discount)*v_tax_rate;
 v_total:=v_subtotal-v_discount+v_tax;
 if v_customer_id is not null then v_rewards_earned:=floor(greatest(0,v_subtotal-v_discount)+.00000001)::integer; end if;
 update public.sales set subtotal=v_subtotal,discount=v_discount,tax=v_tax,total=v_total,
  rewards_earned=v_rewards_earned,rewards_redeemed=case when p_redeem then 100 else 0 end,
  rewards_discount=v_rewards_credit,pickup_name=nullif(btrim(p_name),''),payment_method=coalesce(p_payment_method,'Cash')
 where id=v_sale;
 v_result:=jsonb_build_object('sale_id',v_sale,'receipt_no',v_receipt,'subtotal',v_subtotal,'discount',v_discount,
  'tax',v_tax,'total',v_total,'cogs',(select cogs from public.sales where id=v_sale),
  'rewards_earned',v_rewards_earned,'rewards_redeemed',case when p_redeem then 100 else 0 end,
  'rewards_balance',case when v_customer_id is not null then public.erp_rewards_balance(v_customer_id) else null end,
  'payment_method',coalesce(p_payment_method,'Cash'),'lines',v_lines_result);
 insert into public.erp_pos_requests(request_id,user_id,payload,result) values(p_request,auth.uid(),v_payload,v_result);
 return v_result;
end $$;

revoke all on function public.erp_pos_sale(uuid,uuid,jsonb,numeric,text,text,boolean,text) from public,anon;
grant execute on function public.erp_pos_sale(uuid,uuid,jsonb,numeric,text,text,boolean,text) to authenticated;

commit;
