---
title: project-step-rows-above-the-game-cursor-are-normal
description: an undo keeps the steps it reverts so a redo can return through them, so arkham_steps can hold rows ABOVE arkham_games.step; bound every step read by the cursor and clear the block before inserting
---

Undo used to delete the step rows it reverted, which made `arkham_steps` exactly
"the history of this game, contiguous, ending at the game's step". It does not
any more (Nov 2026, the single redo): an undo moves `arkham_games.step` down,
**leaves the rows above it on disk**, and records the pre-undo game JSON in
`arkham_game_redos` so `PUT /games/#/redo` can put the game back without folding
a patch or running the engine. Whatever the player does instead of redoing
deletes the block and the record together — `Api.Arkham.Redo.discardRedo`, called
by every path that persists a step.

So a step row is no longer evidence that the game ever reached that state. Two
things follow, and both have already bitten:

* **Every read of `arkham_steps` must be bounded by `arkham_games.step`.** The
  replay endpoint folded `choicePatchDown` across *all* of a game's steps and
  reported `totalSteps` from the same list, so a game with a pending redo
  replayed a future that had been taken back. `where_ $ steps.step <=. val
  (arkham_gameStep ge)` is the fix; `getApiV1ArkhamGameReplayR` carries it.
* **Nothing may be inserted over the block.** `UniqueStep (gameId, step)` means
  an insert at `cursor + 1` collides with a leftover row, so `discardRedo` runs
  first in `updateGame`, `runMessagesInGroupCore`, the deck-upgrade path and the
  join-a-live-game path. The answer path already had the bare `deleteWhere`; the
  other three did not and would have 500'd on the first action after an undo.

**The delete must be allowed to take the whole block in one statement.**
`arkham_steps` has carried two different BEFORE DELETE guards over time and
`arkham_game_archives` replaced both functions precisely because which one is
attached differs between deployments. `check_step_before_delete`
(`prevent_invalid_step_deletion`, what setup.sql installs) refuses a step at or
below the cursor and is fine. `check_no_higher_step_exists` refuses a step while
a higher one exists for the same game — its per-row `EXISTS` sees the rows queued
behind it in the same statement, so a range delete of N leftovers raises on the
first one and aborts the transaction, which would leave the game unable to take
any action at all. Verified against both functions on a throwaway database. The
`arkham_game_redos` migration retires the strict one wherever it is still
attached; it attaches nothing, because a database with no delete trigger has
paths (the debug game reset) that delete below the cursor on purpose.

**Why the record is a whole game blob and not an inverse patch.** `Choice` holds
only `choicePatchDown`, and an aeson-diff patch cannot be inverted from the
document it produced — a `Rem` does not carry what it removed. The up-patch could
be computed at undo time (`diff` of two values both already in memory) and would
be a few KB instead of ~380KB, but then a redo can fail to apply, and it has to
be diffed against the value actually persisted — which the multi-step path writes
twice, the second time as `toJSON` of a re-parsed `Game`. A verbatim copy cannot
drift, has no failure mode beyond "it no longer decodes", and is deleted on the
next action.

**How to apply:** anything new that reads or writes `arkham_steps` states its
relationship to `arkham_games.step` explicitly. Reads bound by it; writes call
`discardRedo` first. A redo is refused and its record dropped unless
`from_step` still equals the game's step AND the step row it lands on still
exists — that row carries `choiceMessages`, the queue the game was parked on, so
landing there without it resumes the game with an empty queue. Archiving
([[project_game_archiving]], `Api.Arkham.Archive`) takes the steps to S3 and
drops the record with them.

Epic Multiplayer records no redo at all: an undo there reverts shared-counter
deltas in the event row and nothing re-applies them going forward.
