-- Verify arkham-horror-backend:arkham_game_redos on pg

BEGIN;

SELECT id, arkham_game_id, from_step, to_step, game_data, log_entries, created_at
  FROM arkham_game_redos
 WHERE FALSE;

ROLLBACK;
