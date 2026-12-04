-- Deploy arkham-horror-backend:add_product_to_reports to pg
-- requires: create_reports

BEGIN;

-- Which game a report is about. The tracker is shared: one table, one
-- numbering, one communication log, so a reply and an email work the same
-- whichever game the report came from -- but each game gets a board of its
-- own, and this is what the two boards are split on.
--
-- Text rather than an enum, for the reason `kind` and `status` are text: the
-- set is checked at the handler boundary, where a value outside it is a 400,
-- rather than failing to decode a row that is already here.
--
-- 'lcg' is the default and what every existing row means -- the card game is
-- what the tracker was built for, so a report that says nothing is one of its.
ALTER TABLE reports
  ADD COLUMN IF NOT EXISTS product text NOT NULL DEFAULT 'lcg';

-- Third edition has been filing into the shared tracker since it went up,
-- marked only by a '[3e]' the client put at the front of the title. Those are
-- the rows the new board is for, so move them onto it rather than standing it
-- up empty. The prefix is left on the titles: it is what the reporter saw when
-- they filed, and rewriting somebody's words to save four characters of
-- redundancy is not worth it.
UPDATE reports
  SET product = '3ed'
  WHERE product = 'lcg'
    AND title LIKE '[3e]%';

-- Every board query asks for one product's rows in one set of statuses, and
-- the public list asks for one product's open ones. Leading with product
-- because it is the equality the two boards never vary.
CREATE INDEX IF NOT EXISTS idx_reports_product_status
  ON reports (product, status);

COMMIT;
