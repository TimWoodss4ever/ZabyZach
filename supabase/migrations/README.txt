PRODUCTION SQL — Za by Zach operational workflow update
======================================================

File: 202612020002_operational_workflows.sql
Repository destination: supabase/migrations/202612020002_operational_workflows.sql

Run instructions
-----------------
1. Confirm you are signed into the intended Supabase project and have a current backup/restore point.
2. In the GitHub update, include the migration at the repository destination above. This folder is a convenient standalone copy to run; do not upload it to the repository as `production-sql/`.
3. In Supabase Dashboard, open SQL Editor, create a new query, paste the full contents of this file, and run it once.
4. Confirm it completes and returns the final SUCCESS row. If PostgreSQL reports an error, do not deploy the frontend; save the error and review the migration/CI output first.
5. Deploy the frontend only after this migration has completed. If needed, deploy the existing `delivery-estimate` Edge Function after the migration using the existing GitHub workflow.

Safety notes
------------
This migration is transactional and repeat-safe. It adds supplier links, saved tax-rate fields, and server-verified route quotes, and updates known liquid unit labels without changing stored quantities or cost values. It preserves existing transaction rows and payments. It drops/recreates only the named unit/tax CHECK constraints so they can be validated consistently; it does not drop or truncate application tables. Supabase may show its generic “destructive operations” warning because of those constraint changes. Review the SQL file and intended project before running it.

The SQL is written against this ZIP's current schema and deliberately fails closed if expected RPC signatures or source fragments do not match. Do not force-apply it to a different schema.
