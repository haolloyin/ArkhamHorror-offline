-- Revert arkham-horror-backend:add_subscriptions_to_report_views from pg

BEGIN;

DROP INDEX IF EXISTS idx_report_views_subscribed;

ALTER TABLE report_views
  DROP COLUMN IF EXISTS subscribed;

COMMIT;
