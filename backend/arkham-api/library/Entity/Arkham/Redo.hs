{-# LANGUAGE QuasiQuotes #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE UndecidableInstances #-}

module Entity.Arkham.Redo (
  module Entity.Arkham.Redo,
) where

import Relude

import Data.Aeson.Types
import Data.Time.Clock
import Data.UUID
import Database.Persist.Postgresql.JSON ()
import Database.Persist.TH
import Entity
import Entity.Arkham.Game
import Json
import Orphans ()

{- | The state an undo stepped away from, kept so the player can step back into
it exactly once.

One row per game, and it exists only between an undo and whatever the player
does next: a redo consumes it, and any action that advances the game discards it
('Api.Arkham.Redo.discardRedo').

@gameData@ is the whole pre-undo game JSON rather than an inverse patch. A redo
is then a restore -- there is no patch to fail, and nothing to recompute -- and
the row is short-lived enough that the duplicated blob costs nothing durable.

@fromStep@ is the step the game must still be on for this row to mean anything;
@toStep@ is where a redo lands. @logEntries@ are the log rows the undo deleted,
put back so the panel reads as it did before.
-}
mkEntity
  $(discoverEntities)
  [persistLowerCase|
ArkhamGameRedo sql=arkham_game_redos
  Id UUID default=uuid_generate_v4()
  arkhamGameId ArkhamGameId OnDeleteCascade
  fromStep Int
  toStep Int
  gameData Value
  logEntries Value
  createdAt UTCTime
  UniqueGameRedo arkhamGameId
  deriving Generic Show
|]

instance ToJSON ArkhamGameRedo where
  toJSON = genericToJSON $ aesonOptions $ Just "arkhamGameRedo"
  toEncoding = genericToEncoding $ aesonOptions $ Just "arkhamGameRedo"
