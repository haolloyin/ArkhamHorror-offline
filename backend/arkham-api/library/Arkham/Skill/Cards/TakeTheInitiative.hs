module Arkham.Skill.Cards.TakeTheInitiative (takeTheInitiative) where

import Arkham.GameEnv
import Arkham.Helpers.Modifiers
import Arkham.History
import Arkham.Matcher
import Arkham.Skill.Cards qualified as Cards
import Arkham.Skill.Import.Lifted
import Arkham.SkillType

newtype TakeTheInitiative = TakeTheInitiative SkillAttrs
  deriving anyclass (IsSkill, HasAbilities)
  deriving newtype (Show, Eq, ToJSON, FromJSON, Entity)

takeTheInitiative :: SkillCard TakeTheInitiative
takeTheInitiative = skill TakeTheInitiative Cards.takeTheInitiative

-- Read off the card, so the icons are right wherever it is looked at: in hand,
-- on the test, or found in a deck by a search-and-commit effect (#6120).
instance HasModifiersFor TakeTheInitiative where
  getCardModifiers _ = do
    -- we want to include investigators that were eliminated
    histories <- traverse (getHistory PhaseHistory) =<< select Anyone
    let total = sum $ map historyActionsCompleted histories
    pure [RemoveSkillIcons $ replicate (min 3 total) WildIcon | total > 0]

instance RunMessage TakeTheInitiative where
  runMessage msg (TakeTheInitiative attrs) =
    TakeTheInitiative <$> runMessage msg attrs
