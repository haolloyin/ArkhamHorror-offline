---
title: project_taboo_cdfastwindow_rewrite_reverts_a_base_def_fix
description: "a taboo entry that rewrites a whole cdFastWindow REPLACES it, so a fix to the base CardDef's window is silently discarded for any game on that taboo list or later — Counterspell (2) stayed You-scoped after the base def was widened, with no build error and no spec failure (#6092)"
---

`Arkham.Taboo`'s `tabooList<N>Modify` chain is **record-update over the whole
field**, not a patch:

```haskell
tabooList20Modify cdef = case toCardCode cdef of
  "04110" -> cdef { cdFastWindow = Just $ RevealChaosToken #when You (IsSymbol <> ChaosTokenFaceIsNot #autofail) }
```

The list is cumulative (`tabooList25Modify` falls through to 24 … to 20), so
**every** game on taboo list ≥ N gets the taboo's window and the base def's is
never consulted. A fix applied to the `CardDef` in
`Arkham/<Type>/Cards/<Set>.hs` therefore has no effect for those games, and
nothing says so: the build is green, `cdFastWindow` in the source reads
correctly, and no spec covers the taboo variant.

The tell is to print the **effective** def rather than read the source. From a
driver linked against the library:

```haskell
print (cdFastWindow (toCardDef cardInHand), cdCriteria (toCardDef cardInHand))
```

A `PlayerCard` carries its `tabooList` (and `mutated`) in its own JSON, so the
export names the list in play: `jq '.gameEntities.investigators[].taboo'`.

Two consequences worth keeping separate:

- **The taboo entry inherits whatever the author copied.** The real Taboo List
  text for Counterspell (2) changes only the token set ("a non-[auto_fail]
  symbol" instead of "a [skull], [cultist], [tablet], or [elder_thing] chaos
  token"); "is revealed during a skill test **at your location**" is untouched.
  The entry had copied the then-current (also wrong) `#when You`, so widening
  the base def to `affectsOthers Anyone` fixed only taboo-less games. Both
  copies had to change.
- **Fields the taboo does NOT name still come from the base def.** The entry
  above rewrites `cdFastWindow` only, so a `cdCriteria` added to the base def
  (here `DuringSkillTest SkillTestAtYourLocation`, which carries the "at your
  location" half for both windows) does reach a taboo game. That asymmetry is
  what makes the bug hard to see: half the fix lands and half does not.

When fixing a card, grep `library/Arkham/Taboo.hs` for its card code before
believing the base def is the whole story. Only two entries rewrite a window
today (`04110` Counterspell (2), `11075` Spiritual Echo), but any field a taboo
names has the same trap.

**Why:** Diana could not play Counterspell (2) on a [skull] Monterey Jack drew
at her own location. The printed card is "a skill test at your location"; the
base def said `RevealChaosToken #when You`. Widening the base def changed
nothing, because the game was on `TabooList25` and `tabooList20Modify` put the
`You` back (#6092). See [[project_forced_window_who_must_be_you]] for the
converse — a window with too wide a `Who`.
