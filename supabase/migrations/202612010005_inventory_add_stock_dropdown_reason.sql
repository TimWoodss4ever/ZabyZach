-- Allows Add to inventory to be selected from the inventory adjustment reason dropdown.
-- Replaces the RPC safely whether or not earlier add-stock migrations were applied.
begin;

create or replace function public.erp_inventory_add_stock(p_request uuid, p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public
as $$
#variable_conflict use_variable
declare
 previous public.erp_inventory_requests%rowtype;
 item_row public.items%rowtype;
 sku text;
 location_id uuid;
 quantity_to_add numeric;
 current_quantity numeric;
 transaction_id uuid;
 answer jsonb;
begin
 perform public.require_staff();
 if p_request is null or jsonb_typeof(p_payload) is distinct from 'object'
    or not (p_payload ?& array['sku','locationId','quantity','reason']) then
  raise exception 'Request ID and valid add-to-inventory details are required';
 end if;

 -- Match the lock used by erp_inventory_write so adjustments and transfers serialize.
 perform pg_advisory_xact_lock(1179468369,2);
 select * into previous from public.erp_inventory_requests where id=p_request;
 if found then
  if previous.created_by<>auth.uid() or previous.action<>'add_stock' or previous.payload<>p_payload then
   raise exception 'Request ID already used with different data';
  end if;
  return previous.result;
 end if;

 if p_payload->>'reason' is distinct from 'Add to inventory' then
  raise exception 'Choose Add to inventory as the adjustment reason';
 end if;
 sku:=trim(p_payload->>'sku');
 location_id:=(p_payload->>'locationId')::uuid;
 quantity_to_add:=public.erp_purchase_number(p_payload,'quantity',0.000001,1000000000);
 if sku is null or sku='' then raise exception 'Choose an item'; end if;
 if location_id is null or not exists(select 1 from public.locations where id=location_id) then
  raise exception 'Choose a valid location';
 end if;

 select * into item_row from public.items where items.sku=sku for update;
 if not found then raise exception 'Item not found'; end if;
 if item_row.base_unit='each' and quantity_to_add<>trunc(quantity_to_add) then
  raise exception 'Each-unit items require a whole quantity';
 end if;

 select coalesce(sum(quantity),0) into current_quantity
 from public.inventory_transactions
 where item_sku=sku and inventory_transactions.location_id=location_id;
 if current_quantity+quantity_to_add>1000000000 then
  raise exception 'The resulting inventory quantity is too large';
 end if;

 insert into public.inventory_transactions(
  item_sku,location_id,quantity,unit_cost,transaction_type,reason_code,
  reference_document,user_id,metadata
 ) values (
  sku,location_id,quantity_to_add,public.erp_inventory_unit_cost(sku),
  'Adjustment','Add to inventory','ADD-'||p_request::text,auth.uid(),
  jsonb_build_object(
   'adjustment_mode','add_inventory',
   'previous_quantity',current_quantity,
   'added_quantity',quantity_to_add,
   'counted_quantity',current_quantity+quantity_to_add,
   'request_id',p_request
  )
 ) returning id into transaction_id;

 answer:=jsonb_build_object(
  'requestId',p_request,'action','add_stock','resourceId',transaction_id,'variance',quantity_to_add
 );
 insert into public.erp_inventory_requests(id,action,payload,result,created_by)
 values(p_request,'add_stock',p_payload,answer,auth.uid());
 insert into public.erp_inventory_audit(request_id,action,resource_id,before_value,after_value,created_by)
 values(
  p_request,'add_stock',transaction_id::text,
  jsonb_build_object('sku',sku,'locationId',location_id,'onHand',current_quantity),
  jsonb_build_object('sku',sku,'locationId',location_id,'onHand',current_quantity+quantity_to_add,'added',quantity_to_add),
  auth.uid()
 );
 return answer;
end
$$;

revoke all on function public.erp_inventory_add_stock(uuid,jsonb) from public,anon,authenticated;
grant execute on function public.erp_inventory_add_stock(uuid,jsonb) to authenticated;

commit;
