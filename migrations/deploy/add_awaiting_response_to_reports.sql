-- Deploy arkham-horror-backend:add_awaiting_response_to_reports to pg
-- requires: create_reports

BEGIN;

-- When somebody working the board said they were waiting to hear back on this
-- report. The board colours a flagged card so that "I asked them something and
-- heard nothing" is visible without opening every card.
--
-- A timestamp rather than a boolean, because the useful half of the flag is
-- what happened after it: a reply written after this instant is the answer
-- arriving, and the card goes from waiting to answered on its own. A boolean
-- would need a second boolean kept by hand, which is the thing the colour was
-- supposed to save.
--
-- Null is the ordinary state and the default. Cleared, not re-read, whenever
-- the report is acted on again -- a move between columns or a reply from the
-- board side -- so the colour never outlives the question it stood for.
ALTER TABLE reports
  ADD COLUMN IF NOT EXISTS awaiting_response_at timestamptz;

-- The board asks for every flagged card at once, and almost no card is flagged.
-- Partial for the reason the subscription index is: a full index here would be
-- mostly rows that say null.
CREATE INDEX IF NOT EXISTS idx_reports_awaiting_response
  ON reports (awaiting_response_at)
  WHERE awaiting_response_at IS NOT NULL;

COMMIT;
