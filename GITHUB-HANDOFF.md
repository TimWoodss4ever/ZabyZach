# GitHub update handoff

## Install this update

1. In GitHub, start a fresh branch from the current `main` and upload the changed/new files from this package, preserving their repository paths. Do not delete or rename existing files.
2. Commit the branch and open a pull request to `main`. Let the existing ERP checks finish, including the migration/database job. Review any failure before merging.
3. Before merging, compare the branch with current `main`. The supplied archive has ZIP comment `15b2b107d3511f7406f1d4c9ac19979441726aa4`, while `migration-review/baseline.json` and the existing CI baseline guard name `1c201234763b141506bfd0226b6008594524482d` as reviewed `main`. The ZIP contains no `.git` history to resolve this discrepancy. CI checks `origin/main` against the manifest commit; if main has moved, stop and reconcile/rebase the new work rather than overwriting it.
4. Apply `supabase/migrations/202612020002_operational_workflows.sql` to the intended Supabase project before deploying the frontend. Exact run steps and a separately labeled SQL copy are in the companion `production-sql` package.
5. After merge, deploy the frontend through the existing site workflow. If the delivery function source changed, dispatch the existing `Deploy delivery estimate function` workflow after the SQL migration. No workflow file was changed for this update.

## Delivery routing setup

The existing delivery route integration uses Google Routes and reads `GOOGLE_ROUTES_API_KEY` from Supabase Edge Function secrets. No private key is added to frontend files. If the secret is absent or Google routing is unavailable, checkout blocks delivery and keeps pickup available. Google Routes may incur usage charges under the project's existing Google account; this update does not create or purchase an account or key. The existing manual deployment workflow also expects the repository secrets `SUPABASE_ACCESS_TOKEN` and `SUPABASE_PROJECT_ID`.

## Tax-setting behavior

Supplier tax uses the shared Supabase `settings.sales_tax_rate`, which is also used by server-validated customer checkout. The Settings page's “Checkout tax estimate” control is browser-local and only changes its estimate; it does not update the shared server rate. Changing the shared Supabase rate affects future customer orders and newly issued POs. New POs freeze their rate, and historical POs, receipts, payments, and customer orders are not retroactively recalculated. No second tax editor was added.

## Local checks

From the repository root, run `npm ci`, `node --experimental-strip-types tests/run-all.mjs`, and `npm run build`. Browser, Google Routes, Supabase SQL, and live account behavior still need verification in the deployed project.
