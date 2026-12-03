module Arkham.Classes.HasModifiersFor where

import Arkham.Classes.HasGame
import Arkham.Modifier
import Arkham.Prelude
import Arkham.Target
import Control.Monad.Writer.Class
import Data.Map.Monoidal.Strict

type HasModifiersM m = (HasGame m, MonadWriter (MonoidalMap Target [Modifier]) m)

class HasModifiersFor a where
  {- | Modifiers this ENTITY applies, to itself or to anything else.

  Needs an entity, so it runs only where one exists: 'Arkham.Game.preloadModifiers'
  collects it once per message into @gameModifiers@.
  -}
  getModifiersFor :: (HasCallStack, HasModifiersM m) => a -> m ()
  getModifiersFor _ = pure ()

  {- | Modifiers the CARD applies to itself, computable without the card being
  anywhere in particular.

  The half above needs an entity, so it runs only in a zone the engine preloads
  -- and so a card whose printed text changes its own icons had to enumerate the
  zones somebody might read it from: 'InHandEffect' to commit it from hand,
  'PendingCommitEffect' for the commit window (#5777), 'InSearchEffect' for a
  search-and-commit (#6120). Those are facts about the preload pass, not about
  the card, which is why they kept being discovered one bug at a time.

  'Arkham.Helpers.Card.cardOwnModifiers' reads this on demand, from wherever a
  card is being looked at. Two rules follow:

    * It is NEVER preloaded. The 'Entities' instance leaves it at the default
      deliberately; collecting it would make 'iconsForCard' count it twice, once
      out of @gameModifiers@ and once on demand.
    * For one modifier a card implements this OR self-modifies in
      'getModifiersFor', never both. Same double count.

  The argument is the entity rather than the 'Card' so an implementation can
  still read customizations, taboo and owner; 'Arkham.Skill.createSkill' and
  friends fill those in from the card, and the entity is thrown away.
  -}
  getCardModifiers :: (HasCallStack, HasGame m) => a -> m [ModifierType]
  getCardModifiers _ = pure []

instance HasModifiersFor a => HasModifiersFor (With a b) where
  getModifiersFor (With a _) = getModifiersFor a
  getCardModifiers (With a _) = getCardModifiers a
