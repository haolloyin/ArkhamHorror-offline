# A grid-label parser must tolerate an off-grid location

A scenario whose geometry lives in **grid labels** must not assume every location in play
carries one. *Horror in High Gear* parsed the road column straight out of the label:

```haskell
getLabelPosition :: Text -> Int
getLabelPosition label' = case unsnoc label' of
  Just (lbl, _) -> read @Int $ drop 4 $ unpack lbl   -- "road3a" -> "road3" -> "3"
  Nothing -> error "getLabelPosition: impossible"
```

`getRearmostInvestigator` maps it over the label of **every** location holding an
investigator, so a location that is not part of the road fed it garbage:
`"dreamGate"` -> `unsnoc` -> `"dreamGat"` -> `drop 4` -> `"mGat"` ->
**`Prelude.read: no parse`** (#6080). Luke Robinson drew *Detached from Reality* on the
upkeep draw, which placed **Dream-Gate: Pointless Reality** and moved him out of the car;
the next message was *The Chase Is On*'s `Forced - When the round ends` -> `advanceRoad`,
and the game died. `ForkInTheRoad_a/b` and `Intersection_a/b` ability 2 (`select Anywhere`
then `getLabelPosition` on each label) carried the same latent crash, so spending clues to
look ahead would have died too.

Only three cards outside a scenario place a location at all - **Gate Box** (`06013`),
**Detached from Reality** (`06016`) and Shattered Aeons' *Between Worlds* - and the first
two are the Dream-Gate, so any Dream-Eaters investigator reaches this.

Fixed by making the parser total - `getLabelPosition :: Text -> Maybe Int`, via
`T.stripPrefix "road"` + `readMaybe` - and letting an investigator who is off the road be
off the road rather than anchoring the rear. The four location cards needed **no change**:
they compare the position, and `Nothing < Just n`, so an off-grid location is simply not
"further along the road" - the `Maybe` carries the right semantics for free. Watch the
comparison direction when threading it: `maybe False (\s -> pos == Just s) mStopAt`,
because `Nothing == Nothing` would otherwise read as a match.

A **second** crash hid behind the first. With every investigator off the road,
`getRearmostInvestigator` returns `[]`, so `mStopAt` is `Nothing` and only a vehicle or an
enemy still on the road can stop the sweep. Take the car away too and `go` strips every
column and falls into `error "advanceRoad: impossible"` - reproduced by injecting
`Raw RemoveFromGame (AssetTarget <car>)` ahead of the round-end answer. The road now
refuses to strip its final column (`null (getRearLabels $ dropColumn layout)`), and the
empty-layout branch returns the layout instead of erroring.

The lesson generalises past this helper: a label is a display string, not a schema. Parse
it with `readMaybe` and a `stripPrefix` of the expected prefix, never `drop n` + `read`,
and have every caller decide what a location with no grid position means. And a grid
scenario has two separate assumptions to break - that every location is on the grid, and
that something is always left on it - so fixing the parse only gets the first.

See also [[project_road_deck_empties_on_the_last_column]] and
[[project_placegrid_neighbors_from_grid_not_labels]].
