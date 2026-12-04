module Arkham.Event.Events.StormOfSpiritsSpec (spec) where

import Arkham.Event.Cards qualified as Events
import TestImport.New

spec :: Spec
spec = describe "Storm of Spirits" $ do
  it "deals 2 damage to each enemy at the attacked enemy's location" . gameTest $ \self -> do
    withProp @"willpower" 4 self
    attacked <- testEnemy & prop @"health" 5 & prop @"fight" 1
    other <- testEnemy & prop @"health" 5 & prop @"fight" 1
    location <- testLocation
    setChaosTokens [Zero]
    attacked `spawnAt` location
    other `spawnAt` location
    self `moveTo` location
    self `playEvent` Events.stormOfSpirits
    chooseTarget attacked
    startSkillTest
    applyResults
    attacked.damage `shouldReturn` 2
    other.damage `shouldReturn` 2

  -- #6081: the card pushed a hardcoded amount, so a DamageDealt rider (Lita
  -- Chantler, Beat Cop (2), ...) was dropped entirely.
  it "deals any additional damage to the attacked enemy" . gameTest $ \self -> do
    withProp @"willpower" 4 self
    attacked <- testEnemy & prop @"health" 5 & prop @"fight" 1
    other <- testEnemy & prop @"health" 5 & prop @"fight" 1
    location <- testLocation
    setChaosTokens [Zero]
    attacked `spawnAt` location
    other `spawnAt` location
    self `moveTo` location
    run =<< gameModifier (TestSource mempty) (toTarget self) (DamageDealt 1)
    self `playEvent` Events.stormOfSpirits
    chooseTarget attacked
    startSkillTest
    applyResults
    attacked.damage `shouldReturn` 3
    other.damage `shouldReturn` 2
