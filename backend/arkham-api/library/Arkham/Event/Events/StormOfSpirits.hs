module Arkham.Event.Events.StormOfSpirits (stormOfSpirits) where

import Arkham.Action qualified as Action
import Arkham.Aspect hiding (aspect)
import Arkham.Campaigns.TheScarletKeys.Concealed.Helpers
import Arkham.Classes
import Arkham.DamageEffect
import Arkham.Event.Cards qualified as Cards
import Arkham.Event.Import.Lifted
import Arkham.Fight
import Arkham.Helpers.Investigator (DamageFor (..), damageValueFor)
import Arkham.Matcher hiding (AttackDamageEffect, RevealChaosToken)

newtype StormOfSpirits = StormOfSpirits EventAttrs
  deriving anyclass (IsEvent, HasModifiersFor, HasAbilities)
  deriving newtype (Show, Eq, ToJSON, FromJSON, Entity)

stormOfSpirits :: EventCard StormOfSpirits
stormOfSpirits = event StormOfSpirits Cards.stormOfSpirits

instance RunMessage StormOfSpirits where
  runMessage msg e@(StormOfSpirits attrs) = runQueueT $ case msg of
    PlayThisEvent iid (is attrs -> True) -> do
      sid <- getRandom
      aspect iid attrs (#willpower `InsteadOf` #combat) (setTarget attrs <$> mkChooseFight sid iid attrs)
      pure e
    ChoseEnemy sid _ (isSource attrs -> True) _eid -> do
      let tokens = oneOf [#skull, #cultist, #tablet, #elderthing, #autofail]
      onRevealChaosTokenEffect sid tokens attrs attrs $ doStep 1 msg
      pure e
    DoStep 1 (ChoseEnemy _sid _iid (isSource attrs -> True) eid) -> do
      simultaneously $ selectEach (InvestigatorAt $ locationWithEnemy eid) \iid' -> assignDamage iid' attrs 1
      pure e
    Successful (Action.Fight, EnemyTarget eid) iid _ (isTarget attrs -> True) _ -> do
      -- any additional damage is dealt to the attacked enemy
      additional <- damageValueFor 0 iid DamageForEnemy
      others <- select $ EnemyAt (locationWithEnemy eid) <> not_ (EnemyWithId eid)
      let eids = eid : others
      simultaneously $ for_ eids \eid' -> do
        let assignment = if eid == eid' then attack attrs (2 + additional) else isDirect (attack attrs 2)
        push $ DealDamage (toTarget eid') $ delayDamage assignment
      simultaneously $ for_ eids (checkDefeated attrs)
      chooseExposeConcealedVia ExposedByFight iid attrs
      pure e
    _ -> StormOfSpirits <$> liftRunMessage msg attrs
