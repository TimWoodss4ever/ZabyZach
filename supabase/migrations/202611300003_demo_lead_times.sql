-- Requested demo planning assumptions. Existing OPEN PO promises may be revised.
-- No receipts, stock, invoice dates, payments or completed PO promises change.
begin;
select pg_advisory_xact_lock(1179468369,1);
create table if not exists public.erp_demo_lead_time_changes(
 batch text not null,resource_type text not null,resource_id text not null,
 before_value jsonb not null,after_value jsonb not null,changed_at timestamptz not null default clock_timestamp(),
 primary key(batch,resource_type,resource_id)
);
alter table public.erp_demo_lead_time_changes enable row level security;
revoke all on public.erp_demo_lead_time_changes from public,anon,authenticated;
do $update$
declare supplier record;item record;po record;new_value jsonb;expected timestamptz;lead integer;
begin
 -- A supplier has one quoted lead time. Stickers and shirts share Customshirt Co.,
 -- therefore both use 28 days; do not create conflicting per-item promises.
 for supplier in select s.*,
  case when exists(select 1 from public.items i where i.supplier_id=s.id and i.sku in('3000','3001','3101','3102','3103','3104','3105')) then 28 else 10 end as new_lead
  from public.suppliers s where exists(select 1 from public.items i where i.supplier_id=s.id
   and i.sku in('3000','3001','3101','3102','3103','3104','3105','1018','1051','1052','1053','1054','1055'))
 loop
  if exists(select 1 from public.erp_demo_lead_time_changes where batch='nov30-leads-v1' and resource_type='supplier' and resource_id=supplier.id::text) then continue;end if;
  update public.suppliers set quoted_lead_days=supplier.new_lead,erp_revision=erp_revision+1 where id=supplier.id returning to_jsonb(suppliers.*) into new_value;
  insert into public.erp_demo_lead_time_changes values('nov30-leads-v1','supplier',supplier.id::text,to_jsonb(supplier)-'new_lead',new_value,clock_timestamp());
 end loop;
 for item in select i.*,s.quoted_lead_days as new_lead from public.items i join public.suppliers s on s.id=i.supplier_id
  where exists(select 1 from public.erp_demo_lead_time_changes c where c.batch='nov30-leads-v1' and c.resource_type='supplier' and c.resource_id=s.id::text)
 loop
  if exists(select 1 from public.erp_demo_lead_time_changes where batch='nov30-leads-v1' and resource_type='item' and resource_id=item.sku) then continue;end if;
  update public.items set lead_days=item.new_lead where sku=item.sku returning to_jsonb(items.*) into new_value;
  insert into public.erp_demo_lead_time_changes values('nov30-leads-v1','item',item.sku,to_jsonb(item)-'new_lead',new_value,clock_timestamp());
 end loop;
 -- Adjust open orders only when they actually contain one of the requested products.
 -- Mixed orders must wait for the maximum lead time of their lines and supplier.
 for po in select p.* from public.purchase_orders p where p.status in('Draft','Order Sent','Partially Received')
  and exists(select 1 from public.purchase_order_lines l where l.purchase_order_id=p.id
   and l.item_sku in('3000','3001','3101','3102','3103','3104','3105','1018','1051','1052','1053','1054','1055'))
  for update
 loop
  if exists(select 1 from public.erp_demo_lead_time_changes where batch='nov30-leads-v1' and resource_type='purchase_order' and resource_id=po.id::text) then continue;end if;
  select greatest(s.quoted_lead_days,coalesce((select max(i.lead_days) from public.purchase_order_lines l join public.items i on i.sku=l.item_sku where l.purchase_order_id=po.id),0)) into lead from public.suppliers s where s.id=po.supplier_id;
  expected:=(((po.ordered_at at time zone 'America/Denver')::date+lead)::text||' 12:00 America/Denver')::timestamptz;
  update public.purchase_orders set expected_at=expected,erp_quoted_lead_days=lead,erp_revision=erp_revision+1,
   erp_notes=concat_ws(E'\n',nullif(erp_notes,''),'Presentation planning: expected date revised using longer supplier lead time; original promise retained in the lead-time change log.')
   where id=po.id returning to_jsonb(purchase_orders.*) into new_value;
  insert into public.erp_demo_lead_time_changes values('nov30-leads-v1','purchase_order',po.id::text,to_jsonb(po),new_value,clock_timestamp());
 end loop;
end $update$;
commit;
-- Only non-sensitive identifiers and planning dates are displayed for review.
select resource_type,resource_id,before_value->>'name' as name,before_value->>'expected_at' as original_expected,
 after_value->>'expected_at' as revised_expected,after_value->>'quoted_lead_days' as supplier_lead_days,after_value->>'lead_days' as item_lead_days
 from public.erp_demo_lead_time_changes where batch='nov30-leads-v1' order by resource_type,resource_id;
select 'SUCCESS: longer supplier/item lead times and existing open PO dates updated; actual receipts, stock and financial records preserved.' as result;
