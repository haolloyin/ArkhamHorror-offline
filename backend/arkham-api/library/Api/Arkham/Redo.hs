{-# LANGUAGE OverloadedRecordDot #-}

{- | One pending redo per game: the way back into a state an undo stepped out of.

An undo used to delete the steps it reverted, which made it final -- there was
nothing left to go forward through. It now leaves them in place and records the
pre-undo state here, so the next thing the player does decides what happens:

* redo ('Api.Handler.Arkham.Undo.putApiV1ArkhamGameRedoR') restores the recorded
  state and consumes the row;
* anything that advances the game instead calls 'discardRedo', which drops the
  row AND the steps above the game's cursor, so the new step lands on a clean
  chain.

That second half is why 'discardRedo' deletes steps as well as the row, and why
every path that inserts a step calls it first: with an undo no longer tidying up
after itself, a step row above the cursor outlives the request that made it, and
inserting over one is a unique-constraint violation.

Nothing here is on the per-action hot path except 'discardRedo', which is a
single indexed delete against a table holding at most one row per game.
-}
module Api.Arkham.Redo (
  lookupRedo,
  hasPendingRedo,
  recordRedo,
  discardRedo,
  dropRedo,
) where

import Data.Time.Clock (getCurrentTime)
import Database.Persist.Sql (deleteWhereCount)
import Entity.Arkham.LogEntry
import Entity.Arkham.Redo
import Entity.Arkham.Step
import Import
import Import qualified as P

{- | The pending redo for a game, if it has one. Not checked against the game's
step: 'Api.Handler.Arkham.Undo.putApiV1ArkhamGameRedoR' does that, because it
is the only caller that can act on the answer.
-}
lookupRedo :: ArkhamGameId -> DB (Maybe (Entity ArkhamGameRedo))
lookupRedo gameId = P.getBy (UniqueGameRedo gameId)

{- | Whether a redo is on offer for a game sitting at @step@.

The step check is what makes this honest rather than merely hopeful: a row whose
@fromStep@ is not where the game is describes a state the game has since left,
so it is not a redo, it is litter.
-}
hasPendingRedo :: ArkhamGameId -> Int -> DB Bool
hasPendingRedo gameId step =
  maybe False ((== step) . (.fromStep) . entityVal) <$> lookupRedo gameId

{- | Record the state an undo is stepping out of, replacing any earlier one.

Replacing, not stacking: the redo is a single step back into what was just
undone, so a second undo offers the way back to where THAT one started and
forgets the first. The steps the forgotten one would have returned through are
still on disk and are cleaned up by 'discardRedo' when the game next moves
forward.
-}
recordRedo
  :: ArkhamGameId
  -> Int
  -- ^ the step the game is landing on
  -> Int
  -- ^ the step a redo returns to
  -> Value
  -- ^ the pre-undo game JSON
  -> [ArkhamLogEntry]
  -- ^ the log rows the undo deleted
  -> DB ()
recordRedo gameId fromStep toStep gameData logRows = do
  now <- liftIO getCurrentTime
  P.deleteWhere [ArkhamGameRedoArkhamGameId P.==. gameId]
  P.insert_ $ ArkhamGameRedo gameId fromStep toStep gameData (toJSON logRows) now

{- | Make room for a new step at @step + 1@: drop the pending redo and every
step above the game's cursor. 'True' when a redo was actually given up, which is
how the caller knows to tell the table that the button is gone.

Called by every path that persists a new step. Unconditional rather than
guarded by a read: the delete IS the read.
-}
discardRedo :: ArkhamGameId -> Int -> DB Bool
discardRedo gameId step = do
  P.deleteWhere [ArkhamStepArkhamGameId P.==. gameId, ArkhamStepStep P.>. step]
  dropRedo gameId

-- | Drop a game's pending redo, leaving the steps alone. 'True' when there was one.
dropRedo :: ArkhamGameId -> DB Bool
dropRedo gameId = (> 0) <$> deleteWhereCount [ArkhamGameRedoArkhamGameId P.==. gameId]
