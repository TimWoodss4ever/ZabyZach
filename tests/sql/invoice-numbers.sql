-- Disposable test database only. Verify repeat-safe invoice numbering and existing data.
create temporary table invoice_number_preserved as
 select id,to_jsonb(i)-'erp_invoice_number' original,to_jsonb(i)->'erp_invoice_number' number
 from public.supplier_invoices i;
\ir ../../supabase/migrations/202612020001_invoice_numbers.sql
\ir ../../supabase/migrations/202612020001_invoice_numbers.sql
do $$begin
 if exists(select 1 from invoice_number_preserved b join public.supplier_invoices i using(id)
  where b.original is distinct from to_jsonb(i)-'erp_invoice_number' or (b.number is not null and b.number is distinct from to_jsonb(i)->'erp_invoice_number')) then
  raise exception 'Invoice numbering changed existing financial data or an allocated number';end if;
 if exists(select 1 from public.supplier_invoices where erp_invoice_number is null) then
  raise exception 'Invoice number missing';end if;
 if exists(select erp_invoice_number from public.supplier_invoices group by erp_invoice_number having count(*)>1) then
  raise exception 'Duplicate invoice numbers';end if;
end $$;
select 'PASS: permanent invoice numbers are unique/repeat-safe; all existing invoice financial fields preserved.' as result;
