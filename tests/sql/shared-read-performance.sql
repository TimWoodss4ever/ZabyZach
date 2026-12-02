-- Disposable database only: compare cached endpoints with their exact retained cores.
\ir ../../supabase/migrations/202611300002_shared_read_performance.sql
\ir ../../supabase/migrations/202611300002_shared_read_performance.sql
begin;
do $$declare manager uuid;cashier uuid;customer uuid;second_customer uuid:=gen_random_uuid();a jsonb;b jsonb;ts timestamptz;rejected boolean;loc text;business_day date:=(now() at time zone 'America/Denver')::date;begin
 select user_id into manager from public.profiles where role='Manager' limit 1;
 select user_id into cashier from public.profiles where role='Cashier' limit 1;
 select user_id into customer from public.profiles where role='Customer' limit 1;
 perform public.ci_assert(manager is not null and customer is not null,'missing test roles');
 perform set_config('request.jwt.claim.sub',manager::text,true);
 a:=public.erp_reporting_current(business_day-6,business_day);b:=public.erp_reporting_history_fast(business_day-6,business_day,null);perform public.ci_assert(a=b,'report cache altered financial results');
 a:=public.erp_planning_snapshot();b:=public.erp_read_planning_core();perform public.ci_assert(a=b,'planning cache altered data');
 a:=public.erp_inventory_snapshot();b:=public.erp_read_inventory_core();perform public.ci_assert(a=b,'inventory cache altered data');
 a:=public.erp_purchasing_snapshot_current();b:=public.erp_purchasing_snapshot_with_history();perform public.ci_assert(a-'serverRevision'=b,'purchasing cache altered data');
 perform public.ci_assert(public.erp_ordering_options_read()=(select to_jsonb(o) from public.erp_purchasing_options o),'shared options mismatch');
 select created_at into ts from public.erp_read_cache where cache_key like 'read-v1:planning:Manager:%';
 for n in 1..20 loop a:=public.erp_planning_snapshot();end loop;
 perform public.ci_assert((select created_at=ts from public.erp_read_cache where cache_key like 'read-v1:planning:Manager:%'),'unchanged viewers recomputed planning');
 perform public.ci_assert(not exists(select 1 from public.erp_read_cache where cache_key like 'read-v1:%' and payload ? 'userId'),'shared cache retained caller identity');
 update public.erp_purchasing_options set safety_days=safety_days+1;
 a:=public.erp_purchasing_snapshot_current();perform public.ci_assert((a#>>'{options,safety_days}')::numeric=(select safety_days from public.erp_purchasing_options),'settings change did not invalidate cache');
 perform set_config('request.jwt.claim.sub',customer::text,true);
 rejected:=false;begin perform public.erp_planning_snapshot();exception when insufficient_privilege then rejected:=true;end;
 perform public.ci_assert(rejected,'customer read staff cache');
 rejected:=false;begin perform public.erp_ordering_options_read();exception when insufficient_privilege then rejected:=true;end;perform public.ci_assert(rejected,'customer read staff ordering options');
 select name into loc from public.locations where can_sell and name<>'Central Commissary' limit 1;
 a:=public.erp_customer_availability(loc);b:=public.erp_read_availability_core(loc);perform public.ci_assert(a-'as_of'=b-'as_of','availability cache altered stock/reservations');
 perform set_config('request.jwt.claim.sub',manager::text,true);
 update public.erp_customer_availability_options set minimum_recipe_servings=minimum_recipe_servings+1;
 perform set_config('request.jwt.claim.sub',customer::text,true);
 a:=public.erp_customer_availability(loc);b:=public.erp_read_availability_core(loc);perform public.ci_assert(a-'as_of'=b-'as_of','threshold save failed to invalidate customer cache');
 perform set_config('request.jwt.claim.sub','',true);
 rejected:=false;begin perform public.erp_inventory_snapshot();exception when insufficient_privilege then rejected:=true;end;perform public.ci_assert(rejected,'signed-out user read staff cache');
 perform public.ci_assert(not has_function_privilege('authenticated','public.erp_cached_read(text,text)','execute'),'private cache helper exposed');
 perform public.ci_assert(not has_function_privilege('authenticated','public.erp_read_planning_core()','execute'),'private planning core exposed');
end $$;
rollback;

-- Demo lead update is repeat-safe and preserves ledger/financial/closed history.
create temporary table before_lead_ledger as select md5(coalesce(string_agg(to_jsonb(t)::text,'' order by id),'')) digest from public.inventory_transactions t;
create temporary table before_lead_bills as select md5(coalesce(string_agg(to_jsonb(t)::text,'' order by id),'')) digest from public.supplier_invoices t;
create temporary table before_lead_closed as select md5(coalesce(string_agg(to_jsonb(t)::text,'' order by id),'')) digest from public.purchase_orders t where status in('Received','Closed');
\ir ../../supabase/migrations/202611300003_demo_lead_times.sql
create temporary table once_lead_changes as select count(*) n from public.erp_demo_lead_time_changes;
\ir ../../supabase/migrations/202611300003_demo_lead_times.sql
select public.ci_assert((select n=(select count(*) from public.erp_demo_lead_time_changes) from once_lead_changes),'rerun duplicated change records');
select public.ci_assert((select digest=(select md5(coalesce(string_agg(to_jsonb(t)::text,'' order by id),''))from public.inventory_transactions t)from before_lead_ledger),'lead update changed stock');
select public.ci_assert((select digest=(select md5(coalesce(string_agg(to_jsonb(t)::text,'' order by id),''))from public.supplier_invoices t)from before_lead_bills),'lead update changed invoices');
select public.ci_assert((select digest=(select md5(coalesce(string_agg(to_jsonb(t)::text,'' order by id),''))from public.purchase_orders t where status in('Received','Closed'))from before_lead_closed),'lead update changed completed PO history');
select public.ci_assert(not exists(select 1 from public.items where sku in('3000','3001','3101','3102','3103','3104','3105') and lead_days<>28),'merchandise lead time incorrect');
select public.ci_assert(not exists(select 1 from public.items where sku in('1018','1051','1052','1053','1054','1055') and lead_days<>10),'soda lead time incorrect');
\echo 'PASS: cache equivalence, unchanged-viewer reuse, write invalidation, caller identity/role guards, repeat-safe lead assumptions and financial/history preservation.'

-- Verify the additive invoice identifiers alongside purchasing preservation.
\ir invoice-numbers.sql
