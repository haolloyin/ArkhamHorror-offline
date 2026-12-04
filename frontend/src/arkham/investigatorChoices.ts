import { MessageType } from '@/arkham/types/Message'
import * as ArkhamGame from '@/arkham/types/Game'
import type { Game } from '@/arkham/types/Game'

export type InvestigatorPortraitChoice = { investigatorId: string, index: number }

/* A `TargetLabel` carrying an `InvestigatorTarget` has no label text, and
 * `Question.vue`'s `targetLabelHandledElsewhere` drops it from the button list
 * on the grounds that the investigator's own card is clickable. In a
 * multi-handed game that card lives inside its seat's player tab, so a prompt
 * offering other investigators drew nothing at all and read as "only I can be
 * chosen" (report #6085, parallel Father Mateo sealing a bless token).
 *
 * These are the choices to draw as clickable portraits instead. The membership
 * test is deliberately the same one `targetLabelHandledElsewhere` uses, so the
 * set drawn here is exactly the set it hides: no choice gets two buttons, and
 * an investigator who is not on the board still falls through to the generic
 * `Continue` button. */
export function investigatorPortraitChoices(game: Game, playerId: string): InvestigatorPortraitChoice[] {
  const picks: InvestigatorPortraitChoice[] = []

  ArkhamGame.choices(game, playerId).forEach((choice, index) => {
    if (choice.tag !== MessageType.TARGET_LABEL) return
    const { target } = choice
    if (target.tag !== 'InvestigatorTarget') return
    const investigatorId = target.contents
    if (typeof investigatorId !== 'string') return
    if (!(investigatorId in game.investigators) && !(investigatorId in game.otherInvestigators)) return
    picks.push({ investigatorId, index })
  })

  return picks
}
