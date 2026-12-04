-- Deploy arkham-horror-backend:add_subscriptions_to_report_views to pg
-- requires: create_reports

BEGIN;

-- Whether this account asked to be emailed when the report changes.
--
-- On `report_views` rather than in a table of its own because that row already
-- is one account's state on one report -- when they last looked -- and a
-- subscription is the same shape, keyed the same way, read on the same page. A
-- second table would be a second join to answer "and does the toggle show on?"
--
-- Default false, and no backfill: nobody who filed a report before this column
-- existed agreed to be mailed about it, and the first thing a tracker must not
-- do is start sending mail to people who never asked. Turning it on is a
-- deliberate act on the report's own page.
ALTER TABLE report_views
  ADD COLUMN IF NOT EXISTS subscribed boolean NOT NULL DEFAULT false;

-- Every reply and every column move asks the same question: who wants this
-- report mailed to them? Partial, because the answer is almost always nobody
-- and an index over the whole table would be mostly rows that say no.
CREATE INDEX IF NOT EXISTS idx_report_views_subscribed
  ON report_views (report_id)
  WHERE subscribed;

COMMIT;
