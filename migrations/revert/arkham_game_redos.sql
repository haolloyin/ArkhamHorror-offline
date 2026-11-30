-- Revert arkham-horror-backend:arkham_game_redos from pg

BEGIN;

DROP TABLE IF EXISTS arkham_game_redos;

-- The retired `check_no_higher_step_exists` trigger is NOT put back. Reverting
-- cannot know which deployments had it, under what name, and a fresh database
-- has never had it (see setup.sql); the function itself is untouched and still
-- there to be re-attached by hand if some deployment ever wants it again.

COMMIT;
