import assert from 'node:assert/strict'
import { resolve } from 'node:path'
import test from 'node:test'
import { createServer } from 'vite'

const MATEO_PLAYER = 'c34a8ec2-09af-4ea9-9010-048407bc0261'

// The seats in report #6085's game: 12001, 60351 and parallel Father Mateo.
const investigators = { c12001: {}, c60351: {}, c90081: {} }

const targetChoice = (iid) => ({
  tag: 'TargetLabel',
  target: { tag: 'InvestigatorTarget', contents: iid },
  messages: [
    {
      tag: 'HandleTargetChoice',
      contents: [
        'c90081',
        { tag: 'AbilitySource', contents: [{ tag: 'InvestigatorSource', contents: 'c90081' }, 1] },
        { tag: 'InvestigatorTarget', contents: iid },
      ],
    },
  ],
})

const gameWith = (choices, investigatorsOverride) => ({
  investigators: investigatorsOverride ?? investigators,
  otherInvestigators: {},
  question: { [MATEO_PLAYER]: { tag: 'ChooseOne', choices } },
})

test('a bare investigator target choice becomes a portrait', async (t) => {
  const server = await createServer({
    root: resolve('.'),
    server: { middlewareMode: true },
    appType: 'custom',
    logLevel: 'silent',
  })
  t.after(() => server.close())

  const { investigatorPortraitChoices } =
    await server.ssrLoadModule('/src/arkham/investigatorChoices.ts')

  // Report #6085, step 3330: the elder sign resolved Father Mateo's [fast]
  // ability and offered all three colocated investigators. The prompt drew no
  // buttons, so only the player's own card -- the one on screen -- could be
  // clicked.
  const elderSign = investigatorPortraitChoices(
    gameWith([targetChoice('c12001'), targetChoice('c60351'), targetChoice('c90081')]),
    MATEO_PLAYER,
  )
  assert.deepEqual(elderSign, [
    { investigatorId: 'c12001', index: 0 },
    { investigatorId: 'c60351', index: 1 },
    { investigatorId: 'c90081', index: 2 },
  ])

  // Step 3334: the [fast] use, after Mateo already had a bless sealed.
  const fast = investigatorPortraitChoices(
    gameWith([targetChoice('c12001'), targetChoice('c60351')]),
    MATEO_PLAYER,
  )
  assert.deepEqual(fast, [
    { investigatorId: 'c12001', index: 0 },
    { investigatorId: 'c60351', index: 1 },
  ])

  // Indices are positions in the whole choice list, not in the portrait list,
  // since they are what gets answered.
  const mixed = investigatorPortraitChoices(
    gameWith([
      { tag: 'Label', label: 'choose', messages: [] },
      targetChoice('c60351'),
    ]),
    MATEO_PLAYER,
  )
  assert.deepEqual(mixed, [{ investigatorId: 'c60351', index: 1 }])

  // An investigator who is not on the board has no portrait to draw and no
  // card to click: `targetLabelHandledElsewhere` leaves that choice as a
  // generic button, so this must not claim it.
  assert.deepEqual(
    investigatorPortraitChoices(gameWith([targetChoice('c99999')]), MATEO_PLAYER),
    [],
  )

  // Other target kinds keep their own affordances.
  assert.deepEqual(
    investigatorPortraitChoices(
      gameWith([{ tag: 'TargetLabel', target: { tag: 'LocationTarget', contents: 'c12001' }, messages: [] }]),
      MATEO_PLAYER,
    ),
    [],
  )

  // No question for this player at all.
  assert.deepEqual(investigatorPortraitChoices(gameWith([]), MATEO_PLAYER), [])
})
