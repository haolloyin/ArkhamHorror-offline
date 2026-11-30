module Api.Handler.Arkham.Undo (
  putApiV1ArkhamGameUndoR,
  putApiV1ArkhamGameUndoScenarioR,
  putApiV1ArkhamGameUndoActionR,
  putApiV1ArkhamGameUndoTurnR,
  putApiV1ArkhamGameUndoPhaseR,
  putApiV1ArkhamGameUndoRoundR,
  putApiV1ArkhamGameUndoStepR,
  putApiV1ArkhamGameRedoR,
) where

import Api.Arkham.Epic (getGameUndoFloor, lookupGameEvent, revertEpicDeltasForGameStep)
import Api.Arkham.Helpers
import Api.Arkham.Redo
import Api.Arkham.Types.MultiplayerVariant
import Api.Handler.Arkham.Archive (checkArchiveSeam, isArchiveRefusal)
import Api.Handler.Arkham.Games.Shared (propagateShared, publishToRoom)
import Arkham.Card.CardCode
import Arkham.Epic.Types (SharedEventState)
import Arkham.Game
import Arkham.Game.Diff
import Arkham.Id
import Arkham.Log.Entry (LogEntry (..), LogKind (Chat))
import Control.Lens (view)
import Control.Monad (foldM)
import Control.Monad.Except
import Control.Monad.Random (getRandom)
import Data.Aeson.KeyMap qualified as KM
import Data.Aeson.Patch
import Data.Text qualified as T
import Data.Time.Clock

-- `isNothing` hidden the other way round from the operators below: this file
-- asks about Maybes in Haskell and never about SQL NULL.
import Database.Esqueleto.Experimental hiding (isNothing)
import Entity.Arkham.GameRaw
import Entity.Arkham.LogEntry
import Entity.Arkham.Player
import Entity.Arkham.Redo
import Entity.Arkham.Step
import Import hiding (delete, on, update, (!=.), (<.), (=.), (==.), (>.), (>=.))
import Json
import Network.HTTP.Types.Status qualified as Status

jsonError :: Text -> Json.Value
jsonError msg = object ["error" .= msg]

{- | What an undo leaves behind.

The 'Bool' is whether a redo was recorded ("Api.Arkham.Redo"), which the
handlers pass on to the table so the Redo button appears for everyone at it and
not just the seat that pressed Undo. 'False' for an Epic Multiplayer group game:
an undo there reverts shared counters in the event row, and nothing re-applies
those going forward, so there is no sound way back.
-}
type UndoResult = (ArkhamGame, Maybe (ArkhamEpicEventId, SharedEventState), Bool)

{- | How to answer a refused undo.

409 for one the archive refused: nothing about the request was wrong, the
history it needs is in cold storage, and fetching it is the client's next move.
400 for everything else, as before.
-}
undoErrorStatus :: Json.Value -> Status.Status
undoErrorStatus err = if isArchiveRefusal err then Status.status409 else Status.status400

jsonErrorContents :: ToJSON v => v -> Text -> Json.Value
jsonErrorContents v msg = object ["error" .= msg, "contents" .= v]

maybeToExcept :: Monad m => e -> Maybe a -> ExceptT e m a
maybeToExcept msg Nothing = throwError msg
maybeToExcept _ (Just a) = pure a

maybeToExceptM :: Monad m => e -> m (Maybe a) -> ExceptT e m a
maybeToExceptM msg ma = do
  a <- lift ma
  maybeToExcept msg a

maybeToExceptM_ :: Monad m => e -> m (Maybe a) -> ExceptT e m ()
maybeToExceptM_ msg ma = do
  a <- lift ma
  void $ maybeToExcept msg a

-- | Extract gameScenarioSteps from raw JSON without deserializing to Game.
getScenarioSteps :: Json.Value -> Int
getScenarioSteps (Object obj) =
  case KM.lookup "gameScenarioSteps" obj of
    Just (Number n) -> round n
    _ -> 0
getScenarioSteps _ = 0

{- | Extract a top-level optional Int field from raw JSON without
deserializing to Game. Used to read undo boundary fields.
-}
getMaybeIntField :: Json.Key -> Json.Value -> Maybe Int
getMaybeIntField field (Object obj) =
  case KM.lookup field obj of
    Just (Number n) -> Just (round n)
    _ -> Nothing
getMaybeIntField _ _ = Nothing

{- | The first database step belonging to the scenario now being played.

@gameScenarioSteps@ counts steps within the current scenario and
@gameUndoScenarioStep@ is its value at that scenario's first step, so the
distance back to the first step is the same in both counters. That is the same
assumption 'stepBackToScenarioStep' makes, and it holds: the two advance
one-for-one (an answer bumps the game's step and parks the engine on a question,
which bumps scenarioSteps), and 'StartScenario' resets scenarioSteps to 0 and
undoScenarioStep to 1 together.

Below this step the log describes an EARLIER scenario. Those steps were not
retired -- an undo rewinds the game's step counter and the next action reuses the
numbers above it (see 'stepBackToRawStep' and the insert in
@Api.Handler.Arkham.Games.Shared@) -- so a step from down there is ambiguous as
well as drastic, and #6079 is what happens when one is honoured: a game four
scenarios into The Forgotten Age was thrown back to Threads of Fate.

A game saved before @gameUndoScenarioStep@ existed falls back to 1, which gives
the whole-game floor those games have always had.

'Nothing' when @gameScenarioSteps@ is 0, which is not a floor of "everything is
out of bounds" -- it is no information. A save predating the field decodes to 0
(see the @.!= 0@ in @Arkham.Game.Json@), and a scenario reports 0 until the
engine first parks on a question, so computing a floor from it would refuse
every log-line undo in games that have always allowed them. There is nothing
inside such a scenario to undo back to yet anyway, and the "not in the past"
check still applies.

__This is the fallback, not the first choice.__ The two counters are only
*nearly* in lockstep: the game's step advances on every answer handled, while
scenarioSteps advances when the engine parks on a question, so an answer that
resolves without asking anything -- setup is full of them -- moves one and not
the other. In a real local game the step was 52 against 46 scenarioSteps, six
apart. The drift always makes this read LOW, so it is safe (it never refuses an
undo inside the scenario) but it can sit a handful of steps inside the previous
one. 'scenarioLogFloor' is exact where it is available and is preferred.
-}
getScenarioFirstStep :: Int -> Json.Value -> Maybe Int
getScenarioFirstStep rawStep v
  | steps <= 0 = Nothing
  | otherwise = Just $ rawStep - (steps - fromMaybe 1 (getMaybeIntField "gameUndoScenarioStep" v))
 where
  steps = getScenarioSteps v

{- | The step of the newest scenario banner in a game's log.

The banner is the first row the current scenario writes, so every log row
belonging to this scenario is at or above it -- which makes it an exact floor
for "undo back to here" and refuses nothing the player could legitimately aim
at. It is the same row @Api.Handler.Arkham.Game.LogExport@ builds its sections
from, and the client reads the same banner out of the log it already holds, so
both ends agree on where the scenario starts without a second source of truth.

'Nothing' for a log that predates the banners, which is most long-running
campaigns; 'getScenarioFirstStep' is the fallback there.
-}
scenarioLogFloor :: ArkhamGameId -> DB (Maybe Int)
scenarioLogFloor gameId = do
  rows <- select do
    e <- from $ table @ArkhamLogEntry
    where_ $ e.arkhamGameId ==. val gameId
    -- Parenthesised: `like` is infixr 2, as Admin/Users.hs notes.
    where_ $ e.body `like` (val "$log.scenarioBegins" ++. (%))
    orderBy [desc e.step]
    limit 1
    pure e.step
  pure $ case rows of
    (Value s : _) -> Just s
    _ -> Nothing

{- | Single-step undo. Optimized to avoid the expensive Game<->Value round-trip:
fetches game state as raw JSON (ArkhamGameRaw), applies the patch at the Value
level, then deserializes to Game exactly once for the return value.

Old cost: fromJSON(fetch) + toJSON(patch) + fromJSON(patch) + toJSON(replace) = 4 conversions
New cost: fromJSON(return value only) = 1 conversion
-}
stepBack
  :: Bool
  -> UserId
  -> ArkhamGameId
  -> DB (Either Json.Value UndoResult)
stepBack isDebug userId gameId = do
  lockGame gameId
  rawGame <- get404 (ArkhamGameRawKey gameId)
  runExceptT do
    Entity pid arkhamPlayer <- lift $ getBy404 (UniquePlayer userId gameId)
    let n = arkhamGameRawStep rawGame
    -- Epic Multiplayer: if this game is a group within an event, revert any
    -- shared-counter deltas this step recorded (additive deltas commute, so this
    -- is correct even if other groups moved the counter since) and return the
    -- restored shared state + event id so the caller can propagate it to the
    -- OTHER groups post-commit (so e.g. an undone countermeasure/blob-health spend
    -- is restored on every group's board immediately).
    mEvent <- lift $ lookupGameEvent gameId
    let revertShared :: DB (Maybe (ArkhamEpicEventId, SharedEventState))
        revertShared = case mEvent of
          Nothing -> pure Nothing
          Just (eventEntity, _) -> do
            let eid = entityKey eventEntity
            mShared <- revertEpicDeltasForGameStep eid gameId n
            pure $ (\s -> (eid, s)) <$> mShared
    -- Epic Multiplayer: the per-game undo FLOOR walls off undo across a cross-group
    -- act-clue advance (clues spent + acts flipped in OTHER groups have no sound
    -- local inverse). 0 = no floor (every non-epic game).
    undoFloor <- lift $ getGameUndoFloor gameId
    {- Epic Multiplayer gets no redo: the shared-counter deltas reverted above
    have no forward re-application, so a game whose undo touched the event row
    can only go back. See "Api.Arkham.Redo". -}
    let canRedo = isNothing mEvent
    {- This undo reverts step @n@ and lands on @n - 1@, whose row it requires
    below, so @n - 1@ is the lowest step it reads. A game can be archived and
    still have everything this needs -- it has been played since -- in which case
    this is an ordinary undo and says nothing. -}
    lift (checkArchiveSeam (n - 1) gameId) >>= traverse_ throwError
    Entity _ step <- maybeToExceptM (jsonError "Missing step") $ getBy (UniqueStep gameId n)
    -- never undo the initial step as it can not be redone
    -- NOTE: actually we never want to step back if the patchOperations are empty, the first condition is therefor redundant
    when (step.step <= 0) $ throwError $ jsonErrorContents step "Can't undo the first step"
    when (undoFloor > 0 && step.step <= undoFloor)
      $ throwError
      $ jsonError "Can't undo past the act advance"
    if null (patchOperations $ choicePatchDown step.choice)
      then do
        -- we don't need to apply any real updates so let's just remove the step
        -- ensure previous step exists
        maybeToExceptM_ (jsonError $ "can not go back, at step: " <> tshow n)
          $ getBy (UniqueStep gameId (n - 1))
        -- Parse once before DB changes (data unchanged, just decrement step)
        ge <- case fromJSON @Game rawGame.currentData of
          Error e -> throwError $ jsonError $ T.pack e
          Success g -> pure g
        plan <- lift do
          update \g -> do
            set g [ArkhamGameStep =. val (n - 1)]
            where_ $ g.id ==. val gameId
          removed <- trimLogFrom gameId (n - 1)
          {- The step row STAYS, and so do any above it. It carries the queue the
          game was parked on, which is exactly what a redo has to return through;
          whatever the player does INSTEAD of redoing clears them out
          ('Api.Arkham.Redo.discardRedo'). -}
          when canRedo $ recordRedo gameId (n - 1) n rawGame.currentData removed
          revertShared
        pure
          ( ArkhamGame
              rawGame.name
              ge
              (n - 1)
              rawGame.multiplayerVariant
              rawGame.createdAt
              rawGame.updatedAt
              rawGame.allowSpectators
          , plan
          , canRedo
          )
      else do
        case patchValueWithRecovery rawGame.currentData (choicePatchDown $ arkhamStepChoice step) of
          -- TODO: We need to add back the gameActionDiff
          -- ensure previous step exists
          Error e -> throwError $ jsonError $ T.pack e
          Success patchedValue -> do
            maybeToExceptM_ (jsonError $ "can not go back, at step: " <> tshow n)
              $ getBy (UniqueStep gameId (n - 1))

            now <- liftIO getCurrentTime
            seed <- liftIO getRandom

            let finalValue = if isDebug then patchedValue else setGameSeed seed patchedValue

            -- Deserialize exactly once for the return value (PublicGame + Solo mode)
            ge <- case fromJSON @Game finalValue of
              Error e -> throwError $ jsonError $ T.pack e
              Success g -> pure g

            let
              arkhamGame =
                ArkhamGame
                  rawGame.name
                  ge
                  (n - 1)
                  rawGame.multiplayerVariant
                  rawGame.createdAt
                  now
                  rawGame.allowSpectators
            lift do
              -- Store raw Value directly, avoiding toJSON :: Game -> Value
              replace (ArkhamGameRawKey gameId)
                $ ArkhamGameRaw
                  rawGame.name
                  finalValue
                  (n - 1)
                  rawGame.multiplayerVariant
                  rawGame.createdAt
                  now
                  rawGame.allowSpectators
              removed <- trimLogFrom gameId (n - 1)
              -- The step row stays; see the note in the branch above.
              when canRedo $ recordRedo gameId (n - 1) n rawGame.currentData removed
              plan <- revertShared

              case rawGame.multiplayerVariant of
                Solo ->
                  replace pid
                    $ arkhamPlayer
                      { arkhamPlayerInvestigatorId = coerce (view activeInvestigatorIdL ge)
                      }
                WithFriends -> pure ()
              pure (arkhamGame, plan, canRedo)

{- | Trim the log an undo invalidates, keeping anything a player typed.

A chat line is not a game event, and rolling the game back does not unsay it.
Rather than delete one, move it just below the step being landed on: that keeps
it in order with the history that survives, and out of the range this undo --
and every later one -- deletes.

Chat rows are found by decoding the payloads in the undone range rather than
reaching into the JSONB from SQL. The range is small for every undo but the
scenario-wide one, and a hand-written @payload ->> 'kind'@ would silently stop
matching the day that field is renamed.

Returns the rows it deleted, which is how a redo puts the log back
("Api.Arkham.Redo"). The moved chat rows are not among them: they were not
deleted, so there is nothing to restore -- a redo leaves them where this put
them, which reads as slightly early rather than as missing.
-}
trimLogFrom :: ArkhamGameId -> Int -> DB [ArkhamLogEntry]
trimLogFrom gameId toStep = do
  rows <- select do
    entries <- from $ table @ArkhamLogEntry
    where_ $ entries.arkhamGameId ==. val gameId
    where_ $ entries.step >=. val toStep
    pure entries
  let
    isChat = maybe False isChatPayload . arkhamLogEntryPayload
    spoken = [eid | Entity eid row <- rows, isChat row]
  {- Not clamped at 0: an undo all the way back to step 0 would then land the
  chat ON 0 and the delete below (>= toStep) would take it after all. The
  column is a plain Int, a negative step just sorts first, and only an undo to
  the very beginning ever produces one. -}
  unless (null spoken) $ update \entries -> do
    set entries [ArkhamLogEntryStep =. val (toStep - 1)]
    where_ $ entries.id `in_` valList spoken
  delete do
    entries <- from $ table @ArkhamLogEntry
    where_ $ entries.arkhamGameId ==. val gameId
    where_ $ entries.step >=. val toStep
  pure [row | Entity _ row <- rows, not (isChat row)]

isChatPayload :: Json.Value -> Bool
isChatPayload v = case fromJSON @LogEntry v of
  Success e -> e.logEntryKind == Chat
  Error _ -> False

putApiV1ArkhamGameUndoR :: ArkhamGameId -> Handler ()
putApiV1ArkhamGameUndoR gameId = do
  Entity userId' user <- getRequestUser
  isDebug <- isJust <$> lookupGetParam "debug"
  userId <- runDB do
    getBy (UniquePlayer userId' gameId) >>= \case
      Nothing | user.admin -> do
        game <- get404 gameId
        player <- get404 @_ @_ @ArkhamPlayer $ coerce $ gameActivePlayerId game.currentData
        pure player.userId
      _ -> pure userId'
  oldPhase <- runDB $ gamePhase . arkhamGameCurrentData <$> get404 gameId
  result <- runDB (stepBack isDebug userId gameId)
  case result of
    Left err -> do
      liftIO $ print err
      sendStatusJSON (undoErrorStatus err) err
    Right (ArkhamGame {..}, mPropagate, recordedRedo) -> do
      -- The surviving tail, NOT []. An empty list here is not "no change": the
      -- client replaces its log with whatever the update carries, so publishing
      -- [] blanked the whole panel until the next refresh. The multi-step
      -- handler below has always refetched; this one did not.
      gameLog <- runDB $ gameLogToLogEntries <$> getGameLogTail gameId gameLogTailSize
      publishToRoom gameId
        $ GameUpdate
        $ PublicGame gameId arkhamGameName gameLog arkhamGameCurrentData
      when (oldPhase /= gamePhase arkhamGameCurrentData)
        $ publishToRoom gameId
        $ PhaseChanged (gamePhase arkhamGameCurrentData)
      -- To the whole room, not just this seat: the undo moved the table, so the
      -- way back is on offer to whoever is looking at it.
      publishToRoom gameId $ RedoAvailable recordedRedo
      -- Epic Multiplayer: if this undo reverted shared-counter deltas (a
      -- commutative counter like countermeasures / blob health), propagate the
      -- restored shared state across the WHOLE event POST-COMMIT (outside the game
      -- lock, so we can take the other groups' locks without a game->game
      -- deadlock): broadcast it and re-sync each OTHER group's board so the
      -- restored value is available everywhere immediately, not on their next
      -- action. The origin game already reflects the revert via its own patch, so
      -- it is skipped.
      for_ mPropagate \(eid, shared) -> propagateShared eid (Just gameId) shared

{- | Take the last undo back.

An undo no longer deletes what it reverted: it moves the game's cursor down,
leaves the steps above it alone, and records the state it stepped out of
("Api.Arkham.Redo"). This restores that state, which is why it is cheap -- there
is no patch to fold and no engine to run, just a game row put back as it was,
with the log rows the undo deleted re-inserted behind it.

There is exactly one of these to take. The record is replaced by a second undo
and discarded by anything that advances the game, so "redo" always means "undo
that undo" and never walks a history forward.

Three ways to be refused, all of which delete the record rather than leave it to
be tried again:

* the game is no longer on the step the record describes -- something advanced
  it, so the state in the record is not the one this game left;
* the step a redo lands on is gone, which means the game's history was archived
  in the meantime ("Api.Arkham.Archive"). Landing there without it would resume
  the game with an empty message queue;
* the recorded JSON no longer decodes as a 'Game'.
-}
putApiV1ArkhamGameRedoR :: ArkhamGameId -> Handler ()
putApiV1ArkhamGameRedoR gameId = do
  userId <- getRequestUserId
  eResult <- runDB do
    lockGame gameId
    rawGame <- get404 (ArkhamGameRawKey gameId)
    runExceptT do
      Entity pid arkhamPlayer <- lift $ getBy404 (UniquePlayer userId gameId)
      Entity redoId redo <-
        maybeToExceptM (jsonError "Nothing to redo") $ getBy (UniqueGameRedo gameId)
      {- The step a redo lands on has to still be there: it carries the message
      queue the game was parked on, and landing there without it would resume the
      game with an empty one. Gone means the history was archived in the meantime
      ("Api.Arkham.Archive"). -}
      mStep <- lift $ getBy (UniqueStep gameId redo.toStep)
      let
        -- Everything that has to hold for this record to be worth applying.
        usable :: Either Text (Game, [ArkhamLogEntry])
        usable = do
          {- Not where the record says it left the game: something has advanced it
          since, so the recorded state is not this game's immediate past. -}
          unless (redo.fromStep == arkhamGameRawStep rawGame) $ Left "Nothing to redo"
          when (isNothing mStep) $ Left "The history this redo needs is no longer stored"
          ge <- case fromJSON @Game redo.gameData of
            Error e -> Left $ T.pack e
            Success g -> Right g
          rows <- case fromJSON @[ArkhamLogEntry] redo.logEntries of
            Error e -> Left $ T.pack e
            Success rows -> Right rows
          pure (ge, rows)
      {- A refusal takes the record with it. Every one of them says the recorded
      state is not the way back any more, and a record that cannot be applied is
      only there to be mistaken for one that can. -}
      (ge, logRows) <- case usable of
        Left msg -> do
          lift $ deleteKey redoId
          throwError $ jsonError msg
        Right ok -> pure ok
      now <- liftIO getCurrentTime
      lift do
        {- The recorded JSON, not @toJSON ge@: this is the value the game had, so
        storing it verbatim is what stops a redo drifting from what was undone.
        The seed comes back with it, which is right -- an undo reseeds so a draw
        cannot be retried, and putting the draw back is not retrying it. -}
        replace (ArkhamGameRawKey gameId)
          $ ArkhamGameRaw
            rawGame.name
            redo.gameData
            redo.toStep
            rawGame.multiplayerVariant
            rawGame.createdAt
            now
            rawGame.allowSpectators
        -- The rows the undo deleted, back under the steps they were written for.
        insertMany_ logRows
        deleteKey redoId
        case rawGame.multiplayerVariant of
          Solo ->
            replace pid
              $ arkhamPlayer
                { arkhamPlayerInvestigatorId = coerce (view activeInvestigatorIdL ge)
                }
          WithFriends -> pure ()
        gameLog <- gameLogToLogEntries <$> getGameLogTail gameId gameLogTailSize
        {- The phase as it was, read out of the raw JSON. The other handlers parse
        the whole game again to get this; here the pre-redo value is already in
        hand, and parsing 380KB to compare one field is not worth a second read. -}
        let oldPhase = case rawGame.currentData of
              Object o -> KM.lookup "gamePhase" o
              _ -> Nothing
        pure (rawGame.name, ge, gameLog, oldPhase /= Just (toJSON (gamePhase ge)))

  case eResult of
    Left err -> do
      liftIO $ print err
      sendStatusJSON (undoErrorStatus err) err
    Right (name, ge, gameLog, phaseChanged) -> do
      publishToRoom gameId $ GameUpdate $ PublicGame gameId name gameLog ge
      when phaseChanged $ publishToRoom gameId $ PhaseChanged (gamePhase ge)
      -- Spent. There is one redo, and this was it.
      publishToRoom gameId $ RedoAvailable False

putApiV1ArkhamGameUndoScenarioR :: ArkhamGameId -> Handler ()
putApiV1ArkhamGameUndoScenarioR =
  multiStepUndoHandler stepBackScenario

putApiV1ArkhamGameUndoActionR :: ArkhamGameId -> Handler ()
putApiV1ArkhamGameUndoActionR =
  multiStepUndoHandler (stepBackToBoundary "gameUndoActionStep")

putApiV1ArkhamGameUndoTurnR :: ArkhamGameId -> Handler ()
putApiV1ArkhamGameUndoTurnR =
  multiStepUndoHandler (stepBackToBoundary "gameUndoTurnStep")

putApiV1ArkhamGameUndoPhaseR :: ArkhamGameId -> Handler ()
putApiV1ArkhamGameUndoPhaseR =
  multiStepUndoHandler (stepBackToBoundary "gameUndoPhaseStep")

putApiV1ArkhamGameUndoRoundR :: ArkhamGameId -> Handler ()
putApiV1ArkhamGameUndoRoundR =
  multiStepUndoHandler (stepBackToBoundary "gameUndoRoundStep")

{- | Undo back to a game step the client picked out of the log.

Every entry an action wrote is tagged with the step the game was on BEFORE that
action ran, so landing on that step is exactly "put the game back to just
before this line". The log delete inside 'stepBackToGameStep' is @>= toStep@,
so the chosen line and everything after it go with it.

The target is clamped to the Epic undo floor, refused if it is not actually in
the past, refused if it is outside the scenario being played, and refused if the
log row it came from has moved since the client read it -- so a stale log panel
can neither roll a game forwards, nor past a cross-group act advance, nor out of
its own scenario. See 'stepBackToGameStep'.
-}
putApiV1ArkhamGameUndoStepR :: ArkhamGameId -> Int -> Handler ()
putApiV1ArkhamGameUndoStepR gameId targetStep = do
  -- The seq of the log row the client clicked, so the step can be checked
  -- against the row it came from. Absent from an older client; see
  -- 'stepBackToGameStep'.
  mSeq <- (>>= (readMaybe . T.unpack)) <$> lookupGetParam "seq"
  multiStepUndoHandler (stepBackToGameStep targetStep mSeq) gameId

{- | Shared handler logic for multi-step undo endpoints. Reseeds the game,
replaces the row with an updated `updatedAt`, and rebroadcasts the
truncated game log.
-}
multiStepUndoHandler
  :: (UserId -> ArkhamGameId -> DB (Either Json.Value UndoResult))
  -> ArkhamGameId
  -> Handler ()
multiStepUndoHandler runStepBack gameId = do
  userId <- getRequestUserId
  x <- liftIO getRandom
  now <- liftIO getCurrentTime
  oldPhase <- runDB $ gamePhase . arkhamGameCurrentData <$> get404 gameId
  eResult <- runDB do
    runExceptT do
      (agame, mPropagate, recordedRedo) <- ExceptT $ runStepBack userId gameId
      lift do
        gameLog <-
          reverse . map (toLogRow . entityVal) <$> select do
            entries <- from $ table @ArkhamLogEntry
            where_ $ entries.arkhamGameId ==. val gameId
            -- After landing at agame.step the surviving log entries are exactly those
            -- tagged < agame.step (the log delete drops >= toStep == agame.step).
            where_ $ entries.step <. val agame.step
            -- Order by step (monotonic per game) so the planner can use
            -- idx_arkham_log_entry_gameid_step directly. id (bigserial)
            -- is the within-step tiebreaker. Descending to let the index serve
            -- the LIMIT, then reversed above so the client gets oldest-first
            -- like every other log read -- this used to publish newest-first
            -- and unbounded, so the panel showed a game's OLDEST entries after
            -- an undo.
            orderBy [desc entries.step, desc entries.id]
            limit (fromIntegral gameLogTailSize)
            pure entries

        let g =
              ArkhamGame
                agame.name
                (agame.currentData {gameSeed = x})
                agame.step
                agame.multiplayerVariant
                agame.createdAt
                now
                agame.allowSpectators

        replace gameId g
        pure (g, gameLog, mPropagate, recordedRedo)

  case eResult of
    Left err -> do
      liftIO $ print err
      sendStatusJSON (undoErrorStatus err) err
    Right (ArkhamGame {..}, gameLog, mPropagate, recordedRedo) -> do
      publishToRoom gameId
        $ GameUpdate
        $ PublicGame gameId arkhamGameName gameLog arkhamGameCurrentData
      when (oldPhase /= gamePhase arkhamGameCurrentData)
        $ publishToRoom gameId
        $ PhaseChanged (gamePhase arkhamGameCurrentData)
      publishToRoom gameId $ RedoAvailable recordedRedo
      -- Epic Multiplayer: propagate the restored shared state across the event
      -- post-commit (outside the game lock, so other groups' locks are safe to
      -- take), mirroring single-step undo. The origin already reflects the revert
      -- via its own patch, so it is skipped.
      for_ mPropagate \(eid, shared) -> propagateShared eid (Just gameId) shared

{- | Multi-step scenario undo: roll back to the start of the scenario being
played. That is "gameUndoScenarioStep", not a flat 1: a scenario that hands off
to a second scenario inside the same game (Fortune and Folly, Part II) keeps
counting scenarioSteps, so 1 is the start of the FIRST part (#6019). Games saved
before the field existed have no boundary and fall back to 1, which is what they
have always done.
-}
stepBackScenario
  :: UserId
  -> ArkhamGameId
  -> DB (Either Json.Value UndoResult)
stepBackScenario userId gameId = do
  lockGame gameId
  rawGame <- get404 (ArkhamGameRawKey gameId)
  let target = fromMaybe 1 $ getMaybeIntField "gameUndoScenarioStep" rawGame.currentData
  stepBackToScenarioStep userId gameId rawGame target

{- | Multi-step undo to a boundary recorded in the raw JSON (e.g.
"undoActionStep"). Errors out if the boundary is not set.
-}
stepBackToBoundary
  :: Json.Key
  -> UserId
  -> ArkhamGameId
  -> DB (Either Json.Value UndoResult)
stepBackToBoundary field userId gameId = do
  lockGame gameId
  rawGame <- get404 (ArkhamGameRawKey gameId)
  case getMaybeIntField field rawGame.currentData of
    Nothing -> pure $ Left $ jsonError $ "No boundary set for " <> tshow field
    Just target -> stepBackToScenarioStep userId gameId rawGame target

{- | Multi-step undo to the given target scenarioSteps value. Caller is
responsible for having locked the game and fetched the raw game state.
-}
stepBackToScenarioStep
  :: UserId
  -> ArkhamGameId
  -> ArkhamGameRaw
  -> Int
  -> DB (Either Json.Value UndoResult)
stepBackToScenarioStep userId gameId rawGame targetStep = do
  -- gameScenarioSteps and the game's step are different counters, but they
  -- advance together, so the DISTANCE back is the same in both.
  let n = getScenarioSteps rawGame.currentData - targetStep
  if n <= 0
    then pure $ Left $ jsonError "Nothing to undo"
    else stepBackToRawStep userId gameId rawGame (arkhamGameRawStep rawGame - n)

{- | Multi-step undo to an absolute game step, which is what a log entry names.
Locks and fetches like the other entry points, then shares the body below.

Unlike every other entry point this one is handed a raw step by the client
rather than deriving it from the game, so it is the only one that can be asked
to land somewhere the game has no business going. Two checks before it does
(#6079):

* the step must be in the scenario being played -- see 'getScenarioFirstStep';
* if the client says which log row it clicked, that row must still be at that
  step. Steps are reused after an undo, so a step the client read before a
  rewrite can name a completely different event by the time it is sent.

@mSeq@ is optional because a client that predates it sends no seq; such a
request gets the scenario floor but not the staleness check.
-}
stepBackToGameStep
  :: Int
  -> Maybe Int
  -> UserId
  -> ArkhamGameId
  -> DB (Either Json.Value UndoResult)
stepBackToGameStep targetStep mSeq userId gameId = do
  lockGame gameId
  rawGame <- get404 (ArkhamGameRawKey gameId)
  -- The banner is exact; the counter arithmetic is the fallback for a log too
  -- old to have one. See 'scenarioLogFloor'.
  mBanner <- scenarioLogFloor gameId
  let mFirstStep =
        mBanner <|> getScenarioFirstStep (arkhamGameRawStep rawGame) rawGame.currentData
  runExceptT do
    for_ mFirstStep \firstStep ->
      when (targetStep < firstStep)
        $ throwError
        $ object
          [ "error" .= ("Can't undo past the start of this scenario" :: Text)
          , "scenarioFirstStep" .= firstStep
          , "requestedStep" .= targetStep
          ]
    {- The row the client clicked, if it told us. A mismatch means its log view
    describes a game state that no longer exists, so the step it derived from
    that view means nothing here -- refuse rather than rewind to whatever
    happens to live at that number now. -}
    for_ mSeq \s -> do
      rows <- lift $ select do
        entries <- from $ table @ArkhamLogEntry
        where_ $ entries.arkhamGameId ==. val gameId
        where_ $ entries.seq ==. just (val s)
        pure entries.step
      case rows of
        [Value step'] | step' == targetStep -> pure ()
        _ ->
          throwError
            $ object
              [ "error" .= ("This log entry is out of date; reload the game" :: Text)
              , "requestedStep" .= targetStep
              , "seq" .= s
              ]
    ExceptT $ stepBackToRawStep userId gameId rawGame targetStep

{- | The shared body: revert every step above @requestedStep@. Caller is
responsible for having locked the game and fetched the raw game state.

Optimized to apply a combined patch at the Value level and deserialize only
once for the return value:
  Old cost: fromJSON(fetch) + toJSON(patch) + fromJSON(patch) + toJSON(replace) = 4
  New cost: fromJSON(return value only) = 1
-}
stepBackToRawStep
  :: UserId
  -> ArkhamGameId
  -> ArkhamGameRaw
  -> Int
  -> DB (Either Json.Value UndoResult)
stepBackToRawStep userId gameId rawGame requestedStep = runExceptT do
  when (requestedStep >= arkhamGameRawStep rawGame) $ throwError $ jsonError "Nothing to undo"
  Entity pid arkhamPlayer <- lift $ getBy404 (UniquePlayer userId gameId)
  -- Epic Multiplayer: never let a multi-step undo cross the act-advance floor
  -- (see 'stepBack'); clamp the target up to it. 0 = no floor.
  undoFloor <- lift $ getGameUndoFloor gameId
  let toStep = max undoFloor requestedStep
  {- Checked against the floor-clamped target, not the requested one: the clamp
  can only raise it, and what matters is the lowest row actually read.

  Correctness, not courtesy. Below the seam the select finds only the steps that
  survived archiving, and reverting that partial set would land the game
  somewhere it has never been. -}
  lift (checkArchiveSeam (toStep + 1) gameId) >>= traverse_ throwError
  -- Select the steps to revert as those ABOVE the (possibly floor-clamped) target
  -- rather than the top @n@: identical to @limit n@ when unclamped (steps are
  -- contiguous, so @step > rawStep - n@ is exactly the newest n), but when the
  -- floor clamps @toStep@ up it correctly reverts ONLY the steps above the floor,
  -- keeping the reverted patch, the persisted steps, and @toStep@ consistent.
  steps <- lift $ select do
    steps <- from $ table @ArkhamStep
    where_ $ steps.arkhamGameId ==. val gameId
    where_ $ steps.step >. val toStep
    where_ $ steps.step !=. val 0
    orderBy [desc steps.step]
    pure steps

  removed <- lift do
    -- Move the game cursor. The steps above it are NOT deleted: they are what a
    -- redo returns through, and the next thing to advance the game deletes them
    -- ('Api.Arkham.Redo.discardRedo'). Until then they sit above the cursor,
    -- which is why every reader of @arkham_steps@ has to bound itself by it.
    update \g -> do
      set g [ArkhamGameStep =. val toStep]
      where_ $ g.id ==. val gameId

    -- Log entries are tagged ONE LOWER than their ArkhamStep (the action landing at
    -- ArkhamStep k logs under step k-1), so the log trim must be >= toStep to also
    -- drop the log of the first undone action (the one that landed at toStep+1), not
    -- just > toStep.
    trimLogFrom gameId toStep

  -- Epic Multiplayer: multi-step undo must ALSO revert the shared-counter deltas
  -- recorded on every undone step (single-step 'stepBack' already does), deleting
  -- their ArkhamEpicStep rows — otherwise the shared state goes stale and those rows
  -- orphan into a later double-revert. Fold the per-step reverts (each re-reads the
  -- locked event row, so they compound) into one restored state to propagate
  -- post-commit. Every undone step is above the floor, so reverting it is correct.
  mEvent <- lift $ lookupGameEvent gameId
  mPropagate <- lift $ case mEvent of
    Nothing -> pure Nothing
    Just (eventEntity, _) -> do
      let eid = entityKey eventEntity
      mShared <-
        foldM
          (\acc st -> (<|> acc) <$> revertEpicDeltasForGameStep eid gameId ((entityVal st).step))
          Nothing
          steps
      pure $ (\s -> (eid, s)) <$> mShared

  now <- liftIO getCurrentTime

  let undoPatch = foldMap (choicePatchDown . arkhamStepChoice . entityVal) steps

  case patchValueWithRecovery rawGame.currentData undoPatch of
    Error e -> throwError $ jsonError $ T.pack e
    Success patchedValue -> do
      -- Deserialize exactly once for the return value
      ge <- case fromJSON @Game patchedValue of
        Error e -> throwError $ jsonError $ T.pack e
        Success g -> pure g

      let
        arkhamGame =
          ArkhamGame
            rawGame.name
            ge
            toStep
            rawGame.multiplayerVariant
            rawGame.createdAt
            now
            rawGame.allowSpectators

      -- Epic Multiplayer gets no redo; see 'stepBack'.
      let canRedo = isNothing mEvent
      lift do
        when canRedo
          $ recordRedo gameId toStep (arkhamGameRawStep rawGame) rawGame.currentData removed
        -- Store raw Value directly, avoiding toJSON :: Game -> Value
        -- Note: the handler will replace again with an updated gameSeed
        replace (ArkhamGameRawKey gameId)
          $ ArkhamGameRaw
            rawGame.name
            patchedValue
            toStep
            rawGame.multiplayerVariant
            rawGame.createdAt
            now
            rawGame.allowSpectators

        case rawGame.multiplayerVariant of
          Solo ->
            replace pid
              $ arkhamPlayer
                { arkhamPlayerInvestigatorId = coerce (view activeInvestigatorIdL ge)
                }
          WithFriends -> pure ()
        pure (arkhamGame, mPropagate, canRedo)
