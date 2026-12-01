---
name: project_removetreachery_plus_refused_shuffle_loses_the_card
description: removeTreachery pops the After (Revelation) discard, so pairing it with a shuffle that FAQ 1.13 refuses drops the card out of the game entirely (#6107)
metadata:
  type: project
---

`RemoveTreachery` (`Arkham/Game/Runner.hs:1766`) calls `popMessageMatching_` on
`After (Revelation _ src)` for that treachery — the message whose generic handler
(`Arkham/Treachery/Runner.hs:137`) discards a `Limbo` treachery. So `removeTreachery` is
what *cancels* the discard, and whatever is pushed after it is now the card's ONLY
destination. If that destination silently refuses, the card is in no zone at all: still in
`gameCards` and `storyCards`, referenced by no deck, hand, discard or treachery entry.

Out of Body Experience (04264) did `removeTreachery attrs` then
`shuffleCardsIntoDeck iid [toCard attrs]`. Drawn as the LAST card of the deck, the deck is
empty for the whole revelation (D cards → D+H → draw H → D again), so
[[project_single_card_shuffle_empty_deck]] refused the one-card shuffle and pushed
`CannotShuffleIntoDeck`, which **no runner handles** — only `Arkham/Log/Narrator.hs:752`
reads it, for a log line.

FAQ **(1.13)** says the right answer out loud: *"If this shuffling would occur during the
playing or revelation of a card that is typically discarded after it is resolved, such as
an event or treachery card, it is discarded."*

**Why:** #6107 — Monterey Jack's weakness vanished; the fix is the one-liner
`shuffleIntoDeck iid attrs`.

**How to apply:** never hand-roll `removeTreachery` + `shuffleCardsIntoDeck` for a
treachery putting itself into a deck. Use `shuffleIntoDeck` (`Arkham/Message/Lifted/Card.hs:165`):
it is `whenCanShuffleIn` around `ShuffleIntoDeck`, whose runner
(`Arkham/Game/Runner.hs:2181`) pushes `RemoveTreachery` **and** `ShuffleCardsIntoDeck`
together and routes to `TreacheryOwner`'s deck — and on refusal pushes nothing, so the
surviving `After (Revelation …)` discards the card. `Arkham/Treachery/Cards/ShockingDiscovery.hs`
is the reference shape. Reproduce with `arkham-replay --undo 1/2` and diff the owner's
deck/hand/discard. Related: [[project_engine_gotchas_repo_mirror]]
