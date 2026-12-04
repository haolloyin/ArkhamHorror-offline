{-# LANGUAGE DuplicateRecordFields #-}

module Base.Api.Handler.Settings where

import Database.Esqueleto.Experimental
import Import hiding (update, (=.), (==.))

data UserSettings = UserSettings
  { beta :: Maybe Bool
  , phaseTransitionNotifications :: Maybe Bool
  , allowSpectatorsByDefault :: Maybe Bool
  }
  deriving stock Generic
  deriving anyclass FromJSON

data CurrentUser = CurrentUser
  { username :: Text
  , email :: Text
  , beta :: Bool
  , phaseTransitionNotifications :: Bool
  , allowSpectatorsByDefault :: Bool
  {- ^ what the "allow spectators" switch starts as on the new-game form. Only
  a starting point: the form still sends the value it was left at.
  -}
  }
  deriving stock Generic
  deriving anyclass ToJSON

data SiteSettings = SiteSettings
  { assetHost :: Maybe Text
  , maintenance :: Bool
  , inviteOnly :: Bool
  {- ^ The site is closed to new accounts ('Settings.appInviteOnly'). Sent so
  the client can drop the sign-up link and say registration is closed rather
  than offering a form that 'Base.Api.Handler.Registration' will refuse.
  -}
  , discordInviteUrl :: Maybe Text
  {- ^ The community Discord invite ('Settings.appDiscordInviteUrl'), or
  Nothing where a deployment has not set one, in which case the client leaves
  the panel out.
  -}
  , thirdEditionUrl :: Maybe Text
  {- ^ Where the third edition app is served ('Settings.appThirdEditionUrl'), or
  Nothing on a deployment that does not serve it -- development and the offline
  package -- in which case the client leaves that panel out too.
  -}
  }

instance ToJSON SiteSettings where
  toJSON SiteSettings {assetHost, maintenance, inviteOnly, discordInviteUrl, thirdEditionUrl} =
    object
      [ "assetHost" .= assetHost
      , "maintenance" .= maintenance
      , "inviteOnly" .= inviteOnly
      , "discordInviteUrl" .= discordInviteUrl
      , "thirdEditionUrl" .= thirdEditionUrl
      ]

{- | Allowed through 'Foundation.maintenanceMiddleware', and so the one thing
the client can still ask during a window. It reads no database -- the asset
host is a setting and the flag is a 'TVar' -- which is what makes it safe to
leave open.
-}
getApiV1SiteSettingsR :: Handler SiteSettings
getApiV1SiteSettingsR = do
  assetHost <- getsApp (appAssetHost . appSettings)
  maintenance <- isJust <$> (getsApp appMaintenance >>= readTVarIO)
  inviteOnly <- getsApp (appInviteOnly . appSettings)
  discordInviteUrl <- getsApp (appDiscordInviteUrl . appSettings)
  thirdEditionUrl <- getsApp (appThirdEditionUrl . appSettings)
  pure SiteSettings {..}

putApiV1SettingsR :: Handler CurrentUser
putApiV1SettingsR = do
  userId <- getRequestUserId
  settings <- requireCheckJsonBody
  runDB do
    let UserSettings mBeta mPhaseTransitionNotifications mAllowSpectatorsByDefault = settings
    update \u -> do
      for_ mBeta \value -> set u [UserBeta =. val value]
      for_ mPhaseTransitionNotifications \value ->
        set u [UserPhaseTransitionNotifications =. val value]
      for_ mAllowSpectatorsByDefault \value ->
        set u [UserAllowSpectatorsByDefault =. val value]
      where_ $ u.id ==. val userId
    User
      { userUsername
      , userEmail
      , userBeta
      , userPhaseTransitionNotifications
      , userAllowSpectatorsByDefault
      } <-
      get404 userId
    pure
      $ CurrentUser
        userUsername
        userEmail
        userBeta
        userPhaseTransitionNotifications
        userAllowSpectatorsByDefault
