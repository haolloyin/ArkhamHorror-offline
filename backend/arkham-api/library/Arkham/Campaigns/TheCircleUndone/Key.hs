module Arkham.Campaigns.TheCircleUndone.Key where

import Arkham.Prelude

data TheCircleUndoneKey
  = MissingPersons
  | WasTakenByTheWatcher
  | WasClaimedBySpecters
  | DisappearedIntoTheMist
  | WasPulledIntoTheSpectralRealm
  | PiecesOfEvidenceWereLeftBehind
  | YouAreBeingHunted
  | YouHaveAcceptedYourFate
  | YouHaveRejectedYourFate
  | TheWitches'SpellWasBroken
  | TheWitches'SpellWasCast
  | ErynnWantsToMeet
  | MementosDiscovered
  | TheInvestigatorsAreOnGavriella'sTrail
  | TheInvestigatorsAreOnJerome'sTrail
  | TheInvestigatorsAreOnPenny'sTrail
  | TheInvestigatorsAreOnValentino'sTrail
  | TheInvestigatorsEscapedTheSpectralRealm
  | TheInvestigatorsLearnedNothingOfTheLodge'sSchemes
  | TheInvestigatorsAreNeverSeenOrHeardFromAgain
  | JosefDisappearedIntoTheMist
  | TheInvestigatorsAreEnemiesOfTheLodge
  | TheInvestigatorsRescuedJosef
  | JosefIsAliveAndWell
  | TheInvestigatorsAreMembersOfTheLodge
  | TheInvestigatorsAreDeceivingTheLodge
  | TheInvestigatorsToldTheLodgeAboutTheCoven
  | TheInvestigatorsHidTheirKnowledgeOfTheCoven
  | TheInvestigatorsSurvivedTheWatchersEmbrace
  | HereticsWereUnleashedUntoArkham
  | TheGuardianOfTheTrapEmerged
  | TheInvestigatorsDiscoveredHowToOpenThePuzzleBox
  | TheGuardianOfTheTrapEmergedAndWasDefeated
  | TheInvestigatorsKeptTheirMementosHidden
  | TheInvestigatorsWereInductedIntoTheInnerCircle
  | TheInvestigatorsSidedWithTheLodge
  | TheInvestigatorsSidedWithTheCoven
  | GavriellaIsAlive
  | JeromeIsAlive
  | PennyIsAlive
  | ValentinoIsAlive
  | TheTrueWorkOfTheSilverTwilightLodgeHasBegun
  | CarlSanfordPossessesTheSecretsOfTheUniverse
  | AnetteMasonIsPossessedByEvil
  | GavriellaIsDead
  | JeromeIsDead
  | PennyIsDead
  | ValentinoIsDead
  | TheInvestigatorsContinuedAlone
  | TheInvestigatorsAskedAnetteForAssistance
  | TheInvestigatorsArrestedAnette
  | AnetteTaughtYouTheSpellsOfOld
  | TheInvestigatorsAskedSanfordForAssistance
  | TheInvestigatorsArrestedSanford
  | TheInvestigatorsAssumedControlOfTheSilverTwilightLodge
  | DoomDrawsEverCloser
  | ThePathWindsBeforeYou
  | AzathothDevouredTheUniverse
  | TheLeadInvestigatorHasJoinedThePipersOfAzathoth
  | AzathothSlumbersForNow
  | TheInvestigatorsSignedTheBlackBookOfAzathoth
  | TheInvestigatorsReversedTheIncantation
  | ErynnJoinedTheInvestigators
  | TheCovenOfKeziahHoldsTheWorldInItsGrasp
  deriving stock (Show, Eq, Ord, Generic, Data)
  deriving anyclass ToJSON

{- | Hand-written only so a game saved before the spelling was corrected still
loads.

'TheInvestigatorsKeptTheirMementosHidden' was spelled @Kepts@, and a campaign
log that recorded it persists the constructor name verbatim -- bare (the form
the client sends) and inside the tagged 'Arkham.CampaignLogKey.CampaignLogKey'
form a saved game holds, whose generic branch parses its payload with this
instance. Without the alias every Circle Undone game past Interlude III would
fail to decode. Nothing writes the old spelling any more.
-}
instance FromJSON TheCircleUndoneKey where
  parseJSON = \case
    String "TheInvestigatorsKeptsTheirMementosHidden" ->
      pure TheInvestigatorsKeptTheirMementosHidden
    v -> genericParseJSON defaultOptions v
