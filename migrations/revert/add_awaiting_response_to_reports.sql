-- Revert arkham-horror-backend:add_awaiting_response_to_reports from pg

BEGIN;

DROP INDEX IF EXISTS idx_reports_awaiting_response;

ALTER TABLE reports
  DROP COLUMN IF EXISTS awaiting_response_at;

COMMIT;
