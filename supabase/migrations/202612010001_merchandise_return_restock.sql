-- Merchandise may be returned to inventory. Food and drink returns remain waste-only.
-- Update the existing RPC definition without changing its accounting or idempotency logic.
do $$
declare
  definition text := pg_catalog.pg_get_functiondef(
    'public._apply_return_exchange(text,uuid,uuid,numeric,text,text,jsonb)'::pg_catalog.regprocedure
  );
  old_rule text := 'i.category = ''Beverage'' or i.sku = ''1017''';
  new_rule text := 'i.category = ''Merchandise''';
begin
  if pg_catalog.strpos(definition, old_rule) > 0 then
    definition := pg_catalog.replace(definition, old_rule, new_rule);
    execute definition;
  elsif pg_catalog.strpos(definition, new_rule) = 0 then
    raise exception 'Could not find the expected return restock rule in _apply_return_exchange; inspect the installed function before applying this migration.';
  end if;
end
$$;
