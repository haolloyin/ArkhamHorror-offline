---
name: project_concealed_evade_target_has_four_shapes
description: "A concealed mini-card's evade skill test is targeted by its id coerced to an EnemyId, so a card that also sets its own target (Stealth, Shadowmeld, Sword Cane) produced a ProxyTarget shape isEnemyTarget never matched; the mini-card was never exposed (#6112)"
metadata:
  node_type: memory
  type: project
---

`isEnemyTarget` in `Campaigns/TheScarletKeys/Concealed/Runner.hs` gates the two card-effect
exposure handlers (`PassedSkillTest … (Just Action.Fight/Evade)`). A mini-card arrives there under
**four** target shapes, because the two paths disagree about which id they use:

| path | builds |
|---|---|
| `AttackEnemy` | `toTarget c` → `ConcealedCardTarget cid` |
| `TryEvadeEnemy` | `toTarget eid` → `EnemyTarget (coerce cid)` |

and each is wrapped in `ProxyTarget … mTarget` when the effect set a target of its own.
`isEnemyTarget` (added in 363ed0c184 for the coerced form) only unwrapped the proxy on the
`ConcealedCardTarget` side, so **proxied coerced-enemy** matched nothing. Every evade card that
calls `setTarget attrs` lands exactly there — Stealth 0/3, Shadowmeld 0/5, Sword Cane — so a
successful evasion against a mini-card silently did nothing. A bare `chooseEvadeEnemy` with no
target worked, which is why this survived so long.

Fixed by checking both forms against both the target and `toProxyTarget target`. A widening only;
nothing that matched before stops matching.

**Stealth's `-2 evade` does NOT apply, and that is not a bug.** A mini-card has no fight/evade
value — the difficulty is the location's shroud (Concealed Mini-Cards glossary, FAQ v2.5 Q&A #139).
The one official card that changes it, Rambling Route 09747a/b/c, says "**increase the difficulty**
to fight or evade … by 2", not "+2 evade", precisely because of that. The engine spells Rambling
Route as `EnemyEvade 2` on a `ConcealedCardTarget` purely as an implementation convenience; that is
not a licence for enemy-stat modifiers to reach a mini-card. Stealth's disengage and
"cannot engage you" riders are dead for the same reason, and the glossary's "that effect replaces
the standard effects of the action or ability that exposed it" independently rules them out.

Latent and deliberately left alone: `concealedTestDifficulty` folds its modifier sum with
`if n > 0`, so a *negative* `EnemyFight`/`EnemyEvade` is dropped. Inert today, and unreachable
anyway while the difficulty is a `GameCalculation` baked before the test exists.

Verification: `arkham-replay <export> --undo 6 --answers …` re-takes the Stealth (3) ability, the
evade target and the test; the decoy goes from `flipped:false, known:false, AtLocation` to absent
from `gameEntities.concealed` (set aside, per "if it is a decoy, set it aside out of play").

Related: [[project_concealed_fight_evade_difficulty_entry_points]],
[[project_concealed_target_breaks_enemy_scoped_matchers]],
[[project_concealed_exposure_gate_source_sensitive]], [[project_as_if_enemy_targets_have_three_flavours]].
