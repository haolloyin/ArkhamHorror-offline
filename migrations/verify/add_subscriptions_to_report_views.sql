-- Verify arkham-horror-backend:add_subscriptions_to_report_views on pg

BEGIN;

SELECT subscribed FROM report_views WHERE false;

ROLLBACK;
