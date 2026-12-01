-- Revert arkham-horror-backend:add_table_to_reports from pg

BEGIN;

ALTER TABLE reports
  DROP COLUMN IF EXISTS game_table_id;

COMMIT;
