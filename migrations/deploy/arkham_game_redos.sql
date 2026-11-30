-- Deploy arkham-horror-backend:arkham_game_redos to pg
-- requires: arkham_games

BEGIN;

-- One pending redo per game: the state an undo stepped away from, held until
-- the player either redoes it or does something else.
--
-- An undo no longer deletes the steps it reverts, so the game's own row is the
-- only record of where the cursor is; this table is what makes the way FORWARD
-- recoverable. `game_data` is the whole pre-undo game JSON rather than an
-- inverse patch: a redo is then a restore, with no patch to fail, and the row
-- is dropped the moment anything else advances the game.
--
-- `from_step` is the step the game must still be on for this redo to mean
-- anything; `to_step` is where the redo lands. `log_entries` holds the log rows
-- the undo deleted, so redoing puts the log back as it was.
CREATE TABLE IF NOT EXISTS arkham_game_redos (
  id uuid PRIMARY KEY DEFAULT uuid_generate_v4(),
  arkham_game_id uuid REFERENCES arkham_games (id) ON DELETE CASCADE NOT NULL,
  from_step bigint NOT NULL,
  to_step bigint NOT NULL,
  game_data jsonb NOT NULL,
  log_entries jsonb NOT NULL,
  created_at timestamptz NOT NULL,
  UNIQUE (arkham_game_id)
);

-- Retire `check_no_higher_step_exists`, wherever a deployment still has it on
-- arkham_steps.
--
-- It refuses to delete a step while a higher one exists for the same game, and
-- that is exactly what the next action after an undo now does: an undo leaves
-- the steps it reverted on disk so a redo can return through them, so the
-- action taken INSTEAD of redoing deletes the whole block above the game's
-- cursor in one statement. The check is per row and its EXISTS sees the rows
-- queued behind it in that same statement, so it raises on the first one -- and
-- the raise aborts the transaction, which would leave the game unable to take
-- any action at all.
--
-- The guard that matters survives: `check_step_before_delete`
-- (`prevent_invalid_step_deletion`, which is what setup.sql installs and what a
-- fresh database has always had) still refuses to delete a step at or below the
-- cursor, which is the deletion that would actually destroy history. Only the
-- stricter contiguous-from-the-top rule goes, and only where it was attached:
-- `arkham_game_archives` replaced both functions precisely because which one is
-- live differs between deployments, so this normalises them onto the one
-- setup.sql already describes rather than guessing.
--
-- Nothing is attached here. A database that has `prevent_invalid_step_deletion`
-- keeps it; one that never had a delete trigger is left as it is, because
-- adding one would newly refuse deletes that other paths (the debug game
-- reset) have always been allowed to make.
DO $$
DECLARE tg record;
BEGIN
  FOR tg IN
    SELECT t.tgname
      FROM pg_trigger t
      JOIN pg_class c ON c.oid = t.tgrelid
      JOIN pg_proc p ON p.oid = t.tgfoid
     WHERE c.relname = 'arkham_steps'
       AND p.proname = 'check_no_higher_step_exists'
       AND NOT t.tgisinternal
  LOOP
    EXECUTE format('DROP TRIGGER %I ON arkham_steps', tg.tgname);
  END LOOP;
END $$;

COMMIT;
