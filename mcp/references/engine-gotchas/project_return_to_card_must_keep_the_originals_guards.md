---
name: project_return_to_card_must_keep_the_originals_guards
description: "A Return-to card that re-words the original's effect must carry over the original's \"if it is not already in play\" guards; getSetAsideCard is selectJust, so a missing set-aside card is a hard error that wedges the game (#6084)"
metadata:
  node_type: memory
  type: project
  originSessionId: 2c8395e3-e48a-4f10-8714-2e416dc90489
  modified: 2026-11-30T11:06:29.523Z
---

`getSetAsideCard` (`Helpers/Message.hs:298`) is `selectJust`, so "put the
set-aside X into play" when X is NOT in the set-aside pile is a hard
`Safe.fromJustNote` **error**, not a no-op — and because
`placeSetAsideLocation_` only *queues* its `PlaceLocation`, the exception aborts
the whole handler, so an earlier successful placement in the same `do` block is
lost too. The export tell is a location in play plus the *earlier* card still
sitting in `gameMode.That.setAsideCards`.

#6084: `ReturnToLounge` (54043) placed Vault **and** Library unguarded. The
original `Lounge` (05210) guards exactly this with
`whenM (selectNone $ LocationWithTitle "Library")`, because act 1 **Warm
Welcome** (05200) prints "If the Library is not in play, put it into play" and
takes the Library out of set-aside when it advances. Advance act 1, then enter
the Lounge, and the Forced throws forever — the pending question *is* the Forced
ability, so the scenario is wedged and no choice can get past it.

**How to apply:** when a Return-to (or any re-print) card restates an original's
effect, diff the *implementations*, not just the printed text — the original's
guards are load-bearing even when the new card's wording drops them ("the
set-aside X" already means "only if it is still set aside"). Guard every such
placement, not only the one that bit you: the asymmetry is what hides the next
one. For a repeatable ability that places a set-aside card, the criterion
`SetAsideCardExists (cardIs Cards.x)` (`Criteria.hs:272`, see
`TheDrownedCity/ObsidianCanyons/AncientCanyons.hs:28`) is better than a `whenM`
— it also stops the players paying the cost for nothing.

Unrelated but noted while here: printed Return to Lounge has **no** August
Lindquist clause, yet `ForTheGreaterGood.hs` sets him aside in both versions, so
in Return-to he never enters play and his key stays set aside.

Related: [[project_place_location_card_leaves_the_set_aside_copy]],
[[project_fetchcard_list_first_entry_always_wins]],
[[project_setasideevery_cannot_set_aside_a_weakness]],
[[project_engine_gotchas_repo_mirror]]
