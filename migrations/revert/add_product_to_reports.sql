-- Revert arkham-horror-backend:add_product_to_reports from pg

BEGIN;

DROP INDEX IF EXISTS idx_reports_product_status;

-- The '[3e]' title prefix is still on the rows this moved, so reverting loses
-- only the split, not which reports were third edition's.
ALTER TABLE reports
  DROP COLUMN IF EXISTS product;

COMMIT;
