-- Deploy arkham-horror-backend:add_table_to_reports to pg
-- requires: create_reports

BEGIN;

-- Which third-edition table a report was filed from.
--
-- The three columns beside it -- `game_name`, `game_step`, `export_url` --
-- already say most of what a 3e report needs said, because none of them is a
-- reference: they were copied off the game at filing and outlive it. This is
-- the one thing they cannot carry, and it is what a current version is read
-- through: against the table's version now, the version at filing is how far
-- the reporter has played past what they reported.
--
-- Deliberately NOT a foreign key to `arkham_third_edition_tables`, for two
-- reasons. Third edition is kept removable, and an FK here would make its
-- tables undroppable without first dropping a constraint on a shared table.
-- And a table nobody has touched in thirty days is deleted: ON DELETE SET NULL
-- would then erase which table a report came from, which is the very thing
-- `game_name` and `game_step` exist to survive. A missing row reads as "no
-- current version", not as "no table".
--
-- `game_id` stays what it is -- an `arkham_games` row -- so a report carries
-- one or the other and never both.
ALTER TABLE reports
  ADD COLUMN IF NOT EXISTS game_table_id uuid;

COMMIT;
