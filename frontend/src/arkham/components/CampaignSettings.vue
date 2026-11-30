<script lang="ts" setup>
import { watch, ref, computed } from 'vue'
import campaignJSON from '@/arkham/data/campaigns.json'
import {updateCampaignSettings} from '@/arkham/api'
import {
  CampaignLogSettings,
  CampaignOption,
  CampaignScenario,
  CampaignSetting,
  settingActive,
  completedCampaignScenarioSetting,
  isForcedKey,
  anyForced,
  RecordableSet,
  CrossOutSetting,
RecordableEntry,
Key
} from '@/arkham/types/CampaignSettings'
import CampaignScenarioSetting from '@/arkham/components/CampaignScenarioSetting.vue'
import { Campaign } from '@/arkham/types/Campaign'
import { Game } from '@/arkham/types/Game'

export interface Props {
  game: Game
  campaign: Campaign
  playerId: string
}

const props = defineProps<Props>()

const campaignLog = ref<CampaignLogSettings>({
  keys: [],
  counts: {},
  sets: {},
  options: []
})

const selectedScenario = computed(() => {
  const { step } = props.campaign

  if(step && step.tag === 'ScenarioStep') {
    return step.contents.replace(/^c/, '')
  }

  return null
})

const campaignSettings = ref<CampaignScenario[]>([])

const activeSettings = computed(() => {
  const allActive = campaignSettings.value.filter((s) => settingActive(campaignLog.value, s))
  const firstNotCompleted = allActive.findIndex((s) => !completedCampaignScenarioSetting(campaignLog.value, s))

  return firstNotCompleted === -1
    ? allActive
    : campaignSettings.value.filter((s) => settingActive(campaignLog.value, s)).slice(0, firstNotCompleted + 1)
})

// computed standaloneSettings is a bit of a hack, because nested values change by value
// when we change standaloneSettings they are "cached" so to avoid this we deep copy the
// standaloneSettings in order to never alter its original value.
const computedCampaignSettings = computed<CampaignScenario[]>(() => {
  const c = campaignJSON.find((c) => c.id == props.campaign.id)
  return c ? c.settings as CampaignScenario[] : []
})

const completedCampaignSettings = computed(() => {
  return campaignSettings.value.every((s) =>
    settingActive(campaignLog.value, s)
      ? completedCampaignScenarioSetting(campaignLog.value, s)
      : true
  )
})

const isForced = (s: { scenarioId: string }) => s.scenarioId == selectedScenario.value

watch(computedCampaignSettings, (newSettings) => {
  if (!newSettings) return
  const idx = newSettings.
    findIndex((s) => s.scenarioId === selectedScenario.value)

  const relevantSettings = newSettings.
    filter((s, i) => i < idx || s.force && isForced(s.force))

  const crossOut: CrossOutSetting[] = relevantSettings.
    flatMap((s) => s.settings.
    filter((s): s is CrossOutSetting => s.type === "CrossOut"))

  const sets = crossOut.reduce((a, s) => ({
    ...a,
    [s.key]: {
      recordable: s.recordable,
      entries: s.content.map((s) => ({ tag: "Recorded", value: s.content }))
    }
  }), {})

  const counts = relevantSettings.
    flatMap((s) => s.settings.filter(s => s.type === "ChooseNum")).
    reduce((a, s) => ({ ...a, [s.key]: 0 }), {})

  campaignLog.value = { keys: [], counts, options: [], sets }

  campaignSettings.value = relevantSettings
}, { immediate: true })

interface Uniqueable {
  key: string
  scope?: string
}

// remove any associated recorded sets or keys for settings that are no longer valid
const filterSettings = function() {
  const active = activeSettings.value.reduce((a, s) => {
    s.settings.forEach((t) => {
      if(settingActive(campaignLog.value, t)) {
        if (t.type === 'ChooseRecordable') {
          a.sets.push(t.ckey)
        }
        if (t.type === 'ChooseRecordables') {
          a.sets.push(t.ckey)
        }
        if (t.type === 'CrossOut') {
          a.sets.push(t.ckey)
        }
        if (t.type === 'Record') {
          /* ckey when given, else key. Record is the one set-valued type whose
             `key` doubled as the set key, which left its heading stuck
             rendering the key name ("VIPsInterviewed" humanizes to "V i ps
             interviewed"). Falling back keeps the older data working. */
          a.sets.push(t.ckey ?? t.key)
        }
        if (t.type === 'ForceRecorded') {
          a.sets.push(t.ckey)
          const current = a.forcedSets[t.ckey]
          const entry = { tag: "Recorded", value: t.content } as RecordableEntry
          a.forcedSets[t.ckey] = current
            ? { ...current, entries: [...current.entries, entry] }
            : { recordable: t.recordable, entries: [entry] }
        }
        if (t.type === 'SetRecordable') {
          a.sets.push(t.ckey)
        }
        if (t.type === 'CircleRecordable') {
          a.sets.push(t.ckey)
          /* Seed the printed list in full. The campaign seeds these too, but a
             settings answer is authoritative for any set it names, so the
             entries have to be here even before anything is circled. */
          const current = a.forcedSets[t.ckey]
          const entries = t.content.map((c) => ({ tag: "Recorded", value: c.content }) as RecordableEntry)
          a.forcedSets[t.ckey] = current
            ? { ...current, entries: [...current.entries, ...entries] }
            : { recordable: t.recordable, entries }
        }
        if (t.type === 'SetKey') {
          a.keys.push({ key: t.ckey, scope: s.key })
        }
        if (t.type === 'ForceKey') {
          a.keys.push({ key: t.key, scope: s.key })
          a.forcedKeys.push({ key: t.key, scope: s.key })
        }
        if (t.type === 'ChooseKey') {
          t.content.forEach((c) => {
            if(anyForced(campaignLog.value, t)) {
              if (isForcedKey(campaignLog.value, c)) {
                a.keys.push({ key: c.key, scope: s.key })
                a.forcedKeys.push({ key: c.key, scope: s.key })
              }
            } else {
              a.keys.push({ key: c.key, scope: s.key })
            }
          })
        }
        if (t.type === 'Option') {
          a.options.push(t.key)
        }
        if (t.type === 'ChooseNum') {
          a.counts.push(t.key)
        }
        if (t.type === 'ChooseOption') {
          t.content.forEach((o) => a.options.push(o.key))
        }
      }
    })
    return a
  }, {
    keys: [] as Key[],
    sets: [] as string[],
    options: [] as string[],
    counts: [] as string[],
    forcedKeys: [] as Key[],
    forcedSets: {} as Record<string,RecordableSet>
  })

  const onlyUnique = <T extends Uniqueable,>(value: T, index: number, self: T[]) => {
    const idx = self.findIndex((s: T) =>
      s.scope && value.scope
        ? s.key === value.key && s.scope === value.scope
        : s.key === value.key
    )
    return idx === index
  }

  const onlyUniqueValues = (value: { value: any }, index: any, self: any[]) => {
    const idx = self.findIndex((s: { value: any }) => s.value === value.value)
    return idx === index
  }

  const keys = [...campaignLog.value.keys, ...active.forcedKeys].
    filter((k) => active.keys.some((a) => a.key === k.key && a.scope == k.scope))

  const options = campaignLog.value.options.
    filter((k) => active.options.includes(k.key))

  const counts = {...Object.fromEntries(Object.entries(campaignLog.value.counts).filter(([k]) => active.counts.includes(k)))}

  const sets =
    Object.entries(active.forcedSets).reduce(
      (current, [setKey, value]) => {
        const currentSet = current[setKey]
        current[setKey] = currentSet
          ? { ...currentSet, entries: [...currentSet.entries, ...value.entries].filter(onlyUniqueValues) }
          : { recordable: value.recordable, entries: value.entries }
        return current
      },
      {...Object.fromEntries(Object.entries(campaignLog.value.sets).filter(([k]) => active.sets.includes(k)))}
    )

  campaignLog.value = {
    keys: keys.filter(onlyUnique),
    sets,
    counts,
    options: options.filter(onlyUnique)
  }
}

const setKey = function(step: CampaignScenario, setting: CampaignSetting, key: string) {
  if (setting.type === 'ChooseKey') {
    const current = campaignLog.value
    const keysToRemove = setting.content.filter((k) => k.key !== key).map((k) => k.key)
    campaignLog.value = { ...current, keys: [...current.keys.filter((k) => !keysToRemove.includes(k.key)), {key, scope: step.key }] }
    filterSettings()
  }
}

const setOption = function(setting: CampaignSetting, option: CampaignOption) {
  if (setting.type === 'ChooseOption') {
    const current = campaignLog.value
    const keysToRemove = setting.content.filter((o) => o.key !== option.key).map((o) => o.key)
    campaignLog.value = { ...current, options: [...current.options.filter((o) => !keysToRemove.includes(o.key)), option] }
    filterSettings()
  }
}

const setNum = function(setting: CampaignSetting, value: number) {
  if (setting.type === 'ChooseNum') {
    const current = campaignLog.value
    campaignLog.value = { ...current, counts: {...current.counts, [setting.ckey]: value}}
    filterSettings()
  }
}

const toggleKey = function(step: CampaignScenario, setting: CampaignSetting) {
  if (setting.type === 'SetKey') {
    const current = campaignLog.value
    if (current.keys.some((k) => k.key === setting.ckey)) {
      current.keys = current.keys.filter((k) => k.key !== setting.ckey)
    } else {
      current.keys.push({ key: setting.ckey, scope: step.key })
    }

    filterSettings()
  }
}

const toggleOption = function(setting: CampaignSetting) {
  if (setting.type !== 'Option') {
    return
  }
  const current = campaignLog.value
  if (current.options.map((o) => o.key).includes(setting.key)) {
    current.options = current.options.filter((o) => o.key !== setting.key)
  } else {
    const option = setting.ckey ? { key: setting.key, ckey: setting.ckey } : { key: setting.key }
    current.options.push(option)
  }

  filterSettings()
}

const toggleSet = function(setting: CampaignSetting) {
  if(setting.type === 'SetRecordable') {
    const current = campaignLog.value
    const set = current.sets[setting.ckey]
    if (set) {
      const entry = set.entries.find((e) => e.value === setting.content)
      if (entry) {
        set.entries = set.entries.filter((e) => e.value !== setting.content)
      } else {
        set.entries.push({ tag: "Recorded", value: setting.content })
      }

    } else {
      campaignLog.value = {
        ...current,
        sets: {
          ...current.sets,
          [setting.ckey]: {
            recordable: setting.recordable,
            entries: [{ tag: "Recorded", value: setting.content } as RecordableEntry]
          }
        }
      }
    }
  }

  filterSettings()
}

const chooseRecordable = function(setting: CampaignSetting, value: any) {
  if(setting.type === 'ChooseRecordable') {
    const current = campaignLog.value
    const set = current.sets[setting.ckey]
    if (set) {
      const keysToRemove = setting.content.filter((k: { content: any }) => k.content !== value).map((k: { content: any }) => k.content)
      set.entries = [...set.entries.filter((e) => !keysToRemove.includes(e.value)), { tag: "Recorded", value }]
    } else {
      campaignLog.value = {
        ...current,
        sets: {
          ...current.sets,
          [setting.ckey]: {
            recordable: setting.recordable,
            entries: [{ tag: "Recorded", value } as RecordableEntry]
          }
        }
      }
    }
  }

  filterSettings()
}

const circleRecordable = function(setting: CampaignSetting, value: string) {
  if (setting.type !== 'CircleRecordable') return
  const current = campaignLog.value
  const existing = current.sets[setting.ckey]?.entries ?? []
  const values = setting.content.map((c) => c.content)
  /* Anything already in the set that is not on this printed list is left alone
     (another setting may own it); everything on the list is rewritten so only
     one ends up circled. */
  const untouched = existing.filter((e) => !values.includes(e.value))
  const entries = [
    ...untouched,
    ...values.map((v) => ({ tag: v === value ? "Circled" : "Recorded", value: v }) as RecordableEntry),
  ]
  campaignLog.value = {
    ...current,
    sets: { ...current.sets, [setting.ckey]: { recordable: setting.recordable, entries } },
  }
}

const toggleRecordable = function(setting: CampaignSetting, value: string) {
  if(setting.type === 'Record') {
    const current = campaignLog.value
    const setKey = setting.ckey ?? setting.key
    const set = current.sets[setKey]
    if (set) {
      const hasEntry = set.entries.some((e) => e.value === value)
      set.entries = hasEntry ? set.entries.filter((e) => e.value !== value) : [...set.entries, { tag: "Recorded", value }]

      campaignLog.value = { ...current, sets: {...current.sets, [setKey]: set}}
    } else {
      campaignLog.value = {
        ...current,
        sets: {
          ...current.sets,
          [setKey]: {
            recordable: setting.recordable,
            entries: [{ tag: "Recorded", value } as RecordableEntry]
          }
        }
      }
    }
  }

  filterSettings()
}

const toggleCrossOut = function (key: string, value: string) {
  const current = campaignLog.value
  if (current.sets[key] === undefined) {
    return
  }

  const {entries} = current.sets[key]

  if (entries) {
    const newEntries = entries.
      map<RecordableEntry>((e) =>
        e.value === value ? { value: e.value, tag: e.tag === "Recorded" ? "CrossedOut" : "Recorded" } : e
      )

    campaignLog.value = {
      ...current,
      sets: {
        ...current.sets,
        [key]: { ...current.sets[key], entries: newEntries }
      }
    }

    filterSettings()
  }

}


/* The investigators this prefill is for. The settings form is the continuation
   of the same `chooseDecks` barrier the deck picks run under, so by the time it
   renders every seat has an investigator. */
const investigators = computed(() =>
  Object.values(props.game.investigators).map((i) => ({ id: i.id, name: i.name.title })),
)

/* Supplies are a LIST with repeats, not a set: Provisions, Medicine and Gasoline
   can be held several times over (`availableSupply` in
   Campaigns/TheForgottenAge/Helpers.hs), and the engine counts them with
   `length . filter (== s)`. So this sets a COUNT -- a checkbox just sends 1 or
   0 -- and the payload carries the supply repeated that many times, which is
   what `PickSupply` per element reconstructs. */
const setSupplyCount = function (iid: string, supply: string, count: number) {
  const current = campaignLog.value
  const all = { ...(current.supplies ?? {}) }
  const others = (all[iid] ?? []).filter((s) => s !== supply)
  all[iid] = [...others, ...Array(Math.max(0, count)).fill(supply)]
  campaignLog.value = { ...current, supplies: all }
}

/* Metadata is a raw blob the campaign parses itself, so these write the shapes
   the campaign expects: a number per investigator, a list of investigator ids,
   or a single id. */
const setMetaNum = function (metaKey: string, iid: string, value: number) {
  const current = campaignLog.value
  const meta = { ...(current.meta ?? {}) }
  meta[metaKey] = { ...((meta[metaKey] as Record<string, number>) ?? {}), [iid]: value }
  campaignLog.value = { ...current, meta }
}

const toggleMetaFlag = function (metaKey: string, iid: string) {
  const current = campaignLog.value
  const meta = { ...(current.meta ?? {}) }
  const held = (meta[metaKey] as string[]) ?? []
  meta[metaKey] = held.includes(iid) ? held.filter((i) => i !== iid) : [...held, iid]
  campaignLog.value = { ...current, meta }
}

const setMetaInvestigator = function (metaKey: string, iid: string) {
  const current = campaignLog.value
  campaignLog.value = { ...current, meta: { ...(current.meta ?? {}), [metaKey]: iid } }
}

/* Metadata's own decoder requires supplyPoints and yithians, so send them even
   when nothing set them; and send no meta at all if the campaign has no meta
   controls, so other campaigns are untouched. */
const submit = () => {
  const log = campaignLog.value
  const meta = log.meta
  const payload = meta
    ? { ...log, meta: { supplyPoints: {}, yithians: [], ...meta } }
    : log
  return updateCampaignSettings(props.game.id, payload)
}
</script>

<template>
  <div class="container scroll-container">
    <h2 class="title">{{ $t('campaignSettings.title') }}</h2>
    <CampaignScenarioSetting
      v-for="setting in activeSettings"
      :step="setting"
      :campaignLog="campaignLog"
      :key="setting.key"
      @toggle:key="toggleKey"
      @toggle:option="toggleOption"
      @toggle:set="toggleSet"
      @set:key="setKey"
      @toggle:crossout="toggleCrossOut"
      @set:num="setNum"
      @set:record="chooseRecordable"
      @circle:record="circleRecordable"
      :investigators="investigators"
      @set:supply="setSupplyCount"
      @set:metaNum="setMetaNum"
      @toggle:metaFlag="toggleMetaFlag"
      @set:metaInvestigator="setMetaInvestigator"
      @toggle:record="toggleRecordable"
      @set:option="setOption"
    />
    <button @click="submit" :disabled="!completedCampaignSettings">{{ $t('scenarioSettings.begin') }}</button>
  </div>
</template>

<style scoped>
.container {
  width: 100%;
  margin: 0 auto;
  margin-top: 10px;
  overflow: auto;
  padding: 20px;
  padding-top: 0;
}
.options {
  display: flex;
  margin-bottom: 10px;
  label {
    flex: 1;
    text-align: center;
    margin-left: 10px;
    &:nth-of-type(1) {
      margin-left: 0;
    }
  }
}

input[type=radio] {
  display: none;
  /* margin: 10px; */
}

input[type=radio] + label {
  display:inline-block;
  padding: 4px 12px;
  background-color: hsl(80, 5%, 39%);
  &:hover {
    background-color: hsl(80, 15%, 39%);
  }
  border-color: #ddd;
}

input[type=radio]:checked + label {
  background: var(--button-1);
}

input[type=checkbox] {
  display: none;
  /* margin: 10px; */
}

input[type=checkbox] + label {
  display:inline-block;
  padding: 4px 12px;
  background-color: hsl(80, 5%, 39%);
  &:hover {
    background-color: hsl(80, 15%, 39%);
  }

  &.invert {
    background: var(--button-1);
    &:hover {
      background: var(--button-1);
    }
  }
  border-color: #ddd;
}

input[type=checkbox]:checked + label {
  background: var(--button-1);
  &.invert {
    background-color: hsl(80, 5%, 39%);
  }
}

.invert[type=checkbox] + label {
    background: var(--button-1);
    &:hover {
      background: var(--button-1);
    }
}

.invert[type=checkbox]:checked + label {
  background-color: hsl(80, 5%, 39%);
}
</style>
