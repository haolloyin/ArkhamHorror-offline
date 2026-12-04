module Arkham.Campaign.Campaigns.NightOfTheZealot where

import Arkham.Asset.Cards qualified as Assets
import Arkham.Campaign.Campaigns.NightOfTheZealot.Achievements (runNotzAchievements)
import Arkham.Campaign.Import.Lifted
import Arkham.Campaign.Option
import Arkham.Campaigns.NightOfTheZealot.CampaignSteps
import Arkham.Campaigns.NightOfTheZealot.Import
import Arkham.Helpers.Query

newtype NightOfTheZealot = NightOfTheZealot CampaignAttrs
  deriving newtype (Show, ToJSON, FromJSON, Entity, Eq, HasModifiersFor)

instance IsCampaign NightOfTheZealot where
  campaignTokens = chaosBagContents
  nextStep a = case (toAttrs a).normalizedStep of
    PrologueStep -> continue TheGathering
    TheGathering -> continue TheMidnightMasks
    TheMidnightMasks -> continue TheDevourerBelow
    other -> defaultNextStep other

nightOfTheZealot :: Difficulty -> NightOfTheZealot
nightOfTheZealot = campaign NightOfTheZealot "01" "Night of the Zealot"

instance RunMessage NightOfTheZealot where
  -- Achievement detection first (Return to NOTZ; self-gating, see the
  -- module). Lives on the shared runner so the Return-to campaign inherits it.
  runMessage msg c =
    runQueueT $ campaignI18n $ lift (runNotzAchievements msg) *> case msg of
      CampaignStep PrologueStep -> do
        storyI "prologue"
        nextCampaignStep
        pure c
      {- Lita joins a deck when the option says so, the way every other
      campaign's story-ally option works.

      The scenarios handle 'AddLitaChantler' too, but behind
      @whenM getIsStandalone@ -- and standalone means there is no campaign
      entity at all ('getIsStandalone' is @isNothing <$> selectOne TheCampaign@),
      so exactly one of the two ever fires and she cannot be added twice.

      Without this the option had nowhere to land in a campaign, which is what
      made her unreachable when starting partway through: the setting recorded
      "take Lita" and no deck ever got her. -}
      HandleOption AddLitaChantler -> do
        investigators <- allInvestigators
        forceAddCampaignCardToDeckChoice investigators ShuffleIn Assets.litaChantler
        pure c
      _ -> lift $ defaultCampaignRunner msg c
