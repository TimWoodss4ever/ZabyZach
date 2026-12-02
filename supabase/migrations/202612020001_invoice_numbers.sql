-- Add permanent, server-assigned invoice numbers. No amounts, dates or payments change.
begin;
select pg_advisory_xact_lock(1179468369,20261202);
do $$begin
 if to_regclass('public.supplier_invoices') is null then
  raise exception 'Install shared purchasing before invoice numbering';end if;
end $$;
alter table public.supplier_invoices add column if not exists erp_invoice_number bigint generated always as identity;
create unique index if not exists supplier_invoices_erp_invoice_number_key on public.supplier_invoices(erp_invoice_number);
comment on column public.supplier_invoices.erp_invoice_number is 'Permanent ERP invoice number; assigned by the server, independent of invoice/creation dates. Sequence gaps are normal.';
do $$begin
 if to_regclass('public.erp_read_cache') is not null then
  delete from public.erp_read_cache where cache_key like 'read-v1:purchasing:%';end if;
end $$;
notify pgrst,'reload schema';
commit;
select 'SUCCESS: permanent invoice numbering installed; amounts, dates and payment history preserved.' as result;
