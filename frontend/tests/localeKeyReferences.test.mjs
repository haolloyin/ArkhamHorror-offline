import assert from 'node:assert/strict'
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { join, relative, resolve } from 'node:path'
import test from 'node:test'
import { fileURLToPath, URL } from 'node:url'

import { createServer } from 'vite'

/* The backend writes player-facing choice labels as i18n tokens -- `Label
"$cards.label.mysteriesRemain.placeClue" [...]`. The frontend hands the token
straight to vue-i18n (`handleI18n` in src/arkham/i18n.ts), and vue-i18n returns
the key itself when it does not resolve. So a key that exists on only one side
of the fence is not a silent fallback: the raw key is what the player reads.

That is issue #5951 -- Mysteries Remain offered
"cards.label.mysteriesremain.placecluefrombank" as a choice, because the May 2026
i18n migration landed the Haskell literal (`placeClueFromBank`) and the locale
text (`placeClue`) in two commits 71 seconds apart. Six more cards shipped the
same way, from the same commit, and went unnoticed for months.

Resolution is checked against the real merged `en` message object rather than
the raw JSON files, because `src/locales/en.ts` is where namespaces are actually
assembled -- it aliases `label.cards` onto `cards.label`, spreads some files to
the top level and nests others, and stitches each campaign directory together
through its own aggregator. Reimplementing any of that here would invent
failures the app never has. */
const projectRoot = fileURLToPath(new URL('..', import.meta.url))
const library = resolve(projectRoot, '../backend/arkham-api/library/Arkham')

/* Only absolute tokens: a leading `$`, a namespace, and at least one dot. Keys
 * written relative to a `scope`/`campaignI18n` wrapper are resolved on the
 * backend and cannot be checked from the literal alone. A trailing `.` is
 * sentence punctuation, not part of the key. */
const i18nToken = /\$[A-Za-z0-9_]+\.[A-Za-z0-9_.]+/g

function haskellFiles(directory) {
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const file = join(directory, entry.name)
    return entry.isDirectory() ? haskellFiles(file) : file.endsWith('.hs') ? [file] : []
  })
}

function lineNumber(source, index) {
  return source.slice(0, index).split('\n').length
}

function backendReferences() {
  const references = []

  for (const file of haskellFiles(library)) {
    const source = readFileSync(file, 'utf8')
    for (const match of source.matchAll(i18nToken)) {
      references.push({
        key: match[0].slice(1).replace(/\.+$/, ''),
        at: `${relative(library, file)}:${lineNumber(source, match.index)}`,
      })
    }
  }

  return references
}

/* The per-campaign scopes are no longer in `en.ts` -- they are fetched when a
 * game of that campaign is opened (locales/campaigns.ts). A key under one of
 * them is not missing just because `en.ts` does not carry it, so this mirrors
 * what `loadCampaignMessages` merges: the barrel at `en/<scope>.ts`, the
 * `en/<scope>/index.ts` of a scope split across files, and each homebrew
 * campaign's own locale JSON. Reading them here rather than reimplementing the
 * lookup keeps the test honest about what the running app can resolve. */
const kebabToCamel = (name) =>
  name.split('-').reduce((acc, part, i) => acc + (i ? part.charAt(0).toUpperCase() + part.slice(1) : part), '')

async function lazyScopes(server) {
  const scopes = {}
  const merge = (scope, value) => {
    if (!value || typeof value !== 'object') return
    // `trait` is global; homebrew.ts owns it and campaigns.ts strips it here too.
    const { trait: _trait, ...rest } = value
    scopes[scope] = { ...scopes[scope], ...rest }
  }

  const localeDir = resolve(projectRoot, 'src/locales/en')
  for (const entry of readdirSync(localeDir, { withFileTypes: true })) {
    const module = entry.isDirectory()
      ? `/src/locales/en/${entry.name}/index.ts`
      : entry.name.endsWith('.ts')
        ? `/src/locales/en/${entry.name}`
        : null
    if (!module) continue
    if (entry.isDirectory() && !existsSync(resolve(localeDir, entry.name, 'index.ts'))) continue
    const loaded = await server.ssrLoadModule(module)
    merge(entry.name.replace(/\.ts$/, ''), loaded.default ?? loaded)
  }

  const homebrewDir = resolve(projectRoot, 'homebrew')
  if (existsSync(homebrewDir)) {
    for (const campaign of readdirSync(homebrewDir)) {
      const dir = resolve(homebrewDir, campaign, 'locales/en')
      if (!existsSync(dir)) continue
      for (const file of readdirSync(dir)) {
        if (!file.endsWith('.json')) continue
        merge(kebabToCamel(campaign), JSON.parse(readFileSync(resolve(dir, file), 'utf8')))
      }
    }
  }

  // A Return-to box reuses its parent campaign's prose, as campaigns.ts aliases it.
  if (scopes.theForgottenAge) scopes.returnToTheForgottenAge = scopes.theForgottenAge
  return scopes
}

async function englishMessages(t) {
  const server = await createServer({
    root: projectRoot,
    appType: 'custom',
    logLevel: 'silent',
    server: { middlewareMode: true, hmr: false },
  })
  t.after(() => server.close())
  const eager = (await server.ssrLoadModule('/src/locales/en.ts')).default
  const lazy = await lazyScopes(server)
  /* A root can exist on both sides -- `theLabyrinthsOfLunacy` is a campaign-log
   * scope in en.ts and a standalone scenario's prose under `standalone` -- so
   * merge rather than let either side replace the other wholesale. */
  const merged = { ...lazy }
  for (const [root, value] of Object.entries(eager)) {
    const existing = merged[root]
    merged[root] =
      existing && typeof existing === 'object' && value && typeof value === 'object'
        ? { ...existing, ...value }
        : value
  }
  return merged
}

function lookup(messages, key) {
  return key
    .split('.')
    .reduce((node, segment) => (node && typeof node === 'object' ? node[segment] : undefined), messages)
}

test('every i18n key the backend references resolves in the en locale', async (t) => {
  const messages = await englishMessages(t)

  /* Guard the guard: if en.ts ever failed to load, or `lookup` started handing
   * back truthy junk, every key below would "resolve" and the test would pass
   * while checking nothing. */
  assert.equal(
    typeof lookup(messages, 'cards.label.mysteriesRemain.placeClue'),
    'string',
    'en.ts did not load, or the cards namespace moved',
  )
  assert.equal(
    lookup(messages, 'cards.label.mysteriesRemain.noSuchKeyExists'),
    undefined,
    'lookup resolved a key that does not exist',
  )

  const unresolved = backendReferences()
    .filter(({ key }) => typeof lookup(messages, key) !== 'string')
    .map(({ key, at }) => `${at} $${key}`)

  assert.deepEqual([...new Set(unresolved)].sort(), [])
})
