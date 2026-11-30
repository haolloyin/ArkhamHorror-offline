-- Verify arkham-horror-backend:add_product_to_reports on pg

BEGIN;

SELECT product FROM reports WHERE false;

ROLLBACK;
