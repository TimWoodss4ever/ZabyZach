-- Accept the established 106 oz conversion for standard #10 cans.
-- Clear only the review notes seeded for these items, and only when their
-- current purchase unit and conversion still match that reviewed assumption.
update public.items
set erp_unit_review_note = null
where sku in ('1002', '1010', '1012')
  and purchase_unit = '#10 can'
  and conversion_factor = 106
  and erp_unit_review_note is not null;
