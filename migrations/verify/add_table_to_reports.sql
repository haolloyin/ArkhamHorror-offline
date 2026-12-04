-- Verify arkham-horror-backend:add_table_to_reports on pg

BEGIN;

SELECT game_table_id FROM reports WHERE false;

ROLLBACK;
