-- Verify arkham-horror-backend:add_awaiting_response_to_reports on pg

BEGIN;

SELECT awaiting_response_at FROM reports WHERE false;

ROLLBACK;
