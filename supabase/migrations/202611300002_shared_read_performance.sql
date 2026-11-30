-- Additive read performance only. No checkout, posting, costing or stock-write rules change.
begin;
select pg_advisory_xact_lock(1179468369,300002);
do $check$ begin
 if to_regprocedure('public.erp_read_revision()') is null or to_regprocedure('public.erp_planning_snapshot()') is null
  or to_regprocedure('public.erp_customer_availability(text)') is null then
  raise exception 'Install current completion, MRP and customer availability before this update';
 end if;
end $check$;

-- Retain the current vetted query bodies as private cores, once. On re-install,
-- never copy our wrappers back into themselves.
do $cores$
declare pair text[];definition text;
begin
 foreach pair slice 1 in array array[
  ['erp_planning_snapshot','erp_read_planning_core','()'],
  ['erp_customer_availability','erp_read_availability_core','(text)'],
  ['erp_inventory_snapshot','erp_read_inventory_core','()'],
  ['erp_dashboard_summary','erp_read_dashboard_core','(text)']
 ] loop
  if to_regprocedure('public.'||pair[2]||pair[3]) is null then
   definition:=pg_get_functiondef(to_regprocedure('public.'||pair[1]||pair[3]));
   if definition is null then raise exception 'Required read endpoint missing: %',pair[1];end if;
   execute replace(definition,'FUNCTION public.'||pair[1]||'(','FUNCTION public.'||pair[2]||'(');
  elsif position('public.erp_cached_read(' in pg_get_functiondef(to_regprocedure('public.'||pair[1]||pair[3])))=0 then
   raise exception 'Read endpoint % changed after this update; review newer team work before re-installing',pair[1];
  end if;
  execute 'revoke all on function public.'||pair[2]||pair[3]||' from public,anon,authenticated';
 end loop;
end $cores$;

-- Availability thresholds were introduced after the original invalidation list.
drop trigger if exists erp_report_invalidation on public.erp_customer_availability_options;
create trigger erp_report_invalidation after insert or update or delete or truncate on public.erp_customer_availability_options
 for each statement execute function public.erp_mark_data_change();

create or replace function public.erp_cached_read(p_kind text,p_argument text default '') returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare wanted_key text;rev text;data jsonb;role_name text:=public.current_role();
begin
 -- Check caller on EVERY call, including cache hits. Never share customer identity,
 -- rewards, receipts or order history. These snapshots contain common catalog/stock
 -- data only, or staff-wide records already exposed by the original staff endpoints.
 if auth.uid() is null then raise exception 'Sign-in required' using errcode='42501';end if;
 if p_kind='availability' then
  if role_name is distinct from 'Customer' then raise exception 'Customer role required' using errcode='42501';end if;
 elsif p_kind='purchasing' then
  if role_name is distinct from 'Manager' then raise exception 'Manager role required' using errcode='42501';end if;
 elsif p_kind in('planning','inventory','dashboard') then
  if coalesce(role_name,'') not in('Manager','Cashier') then raise exception 'Staff role required' using errcode='42501';end if;
 else raise exception 'Unknown read scope';end if;
 wanted_key:='read-v1:'||p_kind||':'||role_name||':'||md5(coalesce(p_argument,''));
 rev:=public.erp_read_revision();
 select c.payload into data from public.erp_read_cache c where c.cache_key=wanted_key
  and c.revision=rev and c.created_at>clock_timestamp()-interval '15 seconds';
 if data is null then
  -- Cache hits do not acquire locks. Only a cold fill serializes, avoiding duplicate work.
  perform pg_advisory_xact_lock(hashtextextended(wanted_key,0));
  rev:=public.erp_read_revision();
  select c.payload into data from public.erp_read_cache c where c.cache_key=wanted_key
   and c.revision=rev and c.created_at>clock_timestamp()-interval '15 seconds';
  if data is null then
   case p_kind
    when 'planning' then data:=public.erp_read_planning_core();
    when 'inventory' then data:=public.erp_read_inventory_core();
    when 'availability' then data:=public.erp_read_availability_core(p_argument);
    when 'dashboard' then data:=public.erp_read_dashboard_core(p_argument);
    when 'purchasing' then data:=public.erp_purchasing_snapshot_with_history();
   end case;
   -- Never store one caller's userId in a shared cache payload.
   data:=data-'userId';
   insert into public.erp_read_cache as c(cache_key,revision,payload,created_at)values(wanted_key,rev,data,clock_timestamp())
    on conflict on constraint erp_read_cache_pkey do update set revision=excluded.revision,payload=excluded.payload,created_at=excluded.created_at;
  end if;
 end if;
 if p_kind in('planning','inventory','purchasing') then data:=data||jsonb_build_object('userId',auth.uid());end if;
 return data;
end $$;
revoke all on function public.erp_cached_read(text,text) from public,anon,authenticated;

create or replace function public.erp_planning_snapshot() returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
begin return public.erp_cached_read('planning');end $$;
create or replace function public.erp_inventory_snapshot() returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
begin return public.erp_cached_read('inventory');end $$;
create or replace function public.erp_customer_availability(p_location_name text) returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
begin return public.erp_cached_read('availability',trim(p_location_name));end $$;
create or replace function public.erp_dashboard_summary(p_location text) returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
begin return public.erp_cached_read('dashboard',p_location);end $$;
create or replace function public.erp_purchasing_snapshot_current(p_revision text default null) returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
declare rev text;begin
 if auth.uid() is null or public.current_role() is distinct from 'Manager' then raise exception 'Manager role required' using errcode='42501';end if;
 rev:=public.erp_read_revision();if p_revision=rev then return jsonb_build_object('unchanged',true,'serverRevision',rev);end if;
 return public.erp_cached_read('purchasing')||jsonb_build_object('serverRevision',rev);
end $$;
revoke all on function public.erp_planning_snapshot(),public.erp_inventory_snapshot(),public.erp_customer_availability(text),public.erp_dashboard_summary(text),public.erp_purchasing_snapshot_current(text) from public,anon,authenticated;
grant execute on function public.erp_planning_snapshot(),public.erp_inventory_snapshot(),public.erp_customer_availability(text),public.erp_dashboard_summary(text),public.erp_purchasing_snapshot_current(text) to authenticated;

-- Avoid replaying valuation for a cache hit and share identical Manager reports.
-- Keep all original accounting calculations and their 15-second expiry untouched.
do $reports$
declare fn regprocedure;definition text;needle text;replacement text;
begin
 foreach fn in array array['public.erp_reporting_current(date,date,uuid)'::regprocedure,'public.erp_reporting_inventory_fast(timestamptz,timestamptz)'::regprocedure] loop
  definition:=pg_get_functiondef(fn);
  if position('-- read-performance-fast-hit' in definition)=0 then
   needle:='perform pg_advisory_xact_lock(hashtextextended(key,0));';
   if position(needle in definition)=0 then raise exception 'Report cache query changed; review before installing';end if;
   if fn='public.erp_reporting_current(date,date,uuid)'::regprocedure then
    replacement:=$body$-- read-performance-fast-hit
 select c.payload into data from public.erp_read_cache c where c.cache_key=key and c.revision=rev and c.created_at>now()-interval '15 seconds';
 if data is not null then return data;end if;
 perform pg_advisory_xact_lock(hashtextextended(key,0));$body$;
    definition:=replace(definition,'''report:''||auth.uid()::text||'':''','''report:manager:''');
   else
    replacement:=$body$-- read-performance-fast-hit
 select c.payload into data from public.erp_read_cache c where c.cache_key=key and c.revision=rev and c.created_at>now()-interval '15 seconds';
 if data is not null then
  return query select * from jsonb_to_recordset(data) as r(item_sku text,location_id uuid,opening_quantity numeric,quantity numeric,opening_cost numeric,average_cost numeric,negative_history boolean);
  return;
 end if;
 perform pg_advisory_xact_lock(hashtextextended(key,0));$body$;
   end if;
   execute replace(definition,needle,replacement);
  end if;
 end loop;
end $reports$;

-- One shared ordering source; older browser fields are read-only mirrors.
create or replace function public.erp_ordering_options_read() returns jsonb language plpgsql stable security definer set search_path=pg_catalog,public as $$
begin perform public.require_staff();return(select to_jsonb(o) from public.erp_purchasing_options o);end $$;
revoke all on function public.erp_ordering_options_read() from public,anon,authenticated;
grant execute on function public.erp_ordering_options_read() to authenticated;
-- The later MRP hardening installer recreates the posting helper. Restore the
-- already-reviewed stock visibility guard after that installer, without changing
-- any other part of its current body.
do $guard$
declare target regprocedure:=to_regprocedure('public.erp_plan_post_sale(uuid,jsonb,numeric,numeric,uuid)');
 definition text; patched text; old_count integer; new_count integer;
begin
 -- The disposable CI loader defers the base MRP installation. The current MRP
 -- regression suite reapplies this guard after the final engine is installed.
 if target is null then
  raise notice 'Base MRP posting helper not installed yet. Reapply this guard after MRP.';
  return;
 end if;
 if not (select prosecdef and provolatile='v' from pg_proc where oid=target) then
  raise exception 'Unexpected posting helper permissions or volatility; review before installing';
 end if;
 definition:=pg_get_functiondef(target);
 old_count:=regexp_count(definition,'occurred_at\s*<=\s*now\s*\(\s*\)',1,'i');
 new_count:=regexp_count(definition,'occurred_at\s*<=\s*clock_timestamp\s*\(\s*\)',1,'i');
 if old_count=2 and new_count=0 then
  patched:=regexp_replace(definition,'occurred_at\s*<=\s*now\s*\(\s*\)','occurred_at<=clock_timestamp()','gi');
  execute patched;
 elsif old_count<>0 or new_count<>2 then
  raise exception 'Unexpected stock predicates in posting helper; no function changed';
 end if;
 revoke all on function public.erp_plan_post_sale(uuid,jsonb,numeric,numeric,uuid) from public,anon,authenticated;
end $guard$;

-- Discard cached read payloads only; no business records are affected.
delete from public.erp_read_cache;
commit;
select 'SUCCESS: shared read performance and unified ordering settings installed.' as result;
