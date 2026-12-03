module Arkham.Skill where

import {-# SOURCE #-} Arkham.Card
import Arkham.Id
import Arkham.Skill.Types

createSkill :: IsCard a => a -> InvestigatorId -> SkillId -> Skill
