<script lang="ts" setup>
import { computed } from 'vue';
import { useI18n } from 'vue-i18n';
import { handleEmbeddedI18n } from '@/arkham/i18n';
const { t } = useI18n();
import {
  type CampaignSetting,
  type ChooseKey,
  type CampaignLogSettings,
  type CampaignScenario,
  type CampaignOption,
  settingActive,
  anyForced,
  isForcedKey
} from '@/arkham/types/CampaignSettings'
import { toCapitalizedWords } from '@/arkham/helpers'

const props = withDefaults(defineProps<{
  step: CampaignScenario,
  campaignLog: CampaignLogSettings,
  /* The seats this prefill is for, so the per-investigator controls can draw a
     row each. Empty for a campaign that has none. */
  investigators?: { id: string, name: string }[]
}>(), { investigators: () => [] })

defineEmits<{
  'toggle:key': [step: CampaignScenario, setting: CampaignSetting],
  'toggle:option': [setting: CampaignSetting],
  'toggle:set': [setting: CampaignSetting],
  'set:key': [step: CampaignScenario, setting: CampaignSetting, value: string],
  'set:option': [setting: CampaignSetting, option: CampaignOption],
  'toggle:crossout': [key: string, value: string],
  'set:num': [setting: CampaignSetting, value: number],
  'set:record': [setting: CampaignSetting, value: string]
  'circle:record': [setting: CampaignSetting, value: string]
  'toggle:record': [setting: CampaignSetting, value: string]
  'set:supply': [iid: string, supply: string, count: number]
  'set:metaNum': [metaKey: string, iid: string, value: number]
  'toggle:metaFlag': [metaKey: string, iid: string]
  'set:metaInvestigator': [metaKey: string, iid: string]
}>()

/* A label is either an i18n key the data author wrote, or a bare setting key we
   humanize. The `$` branch used to compute the translation and throw it away,
   so every label fell through to the humanizer -- which lowercases proper nouns
   ("The investigators rescued josef"). Returning it makes the `$` form usable;
   everything without a `$` reads exactly as it did. */
const format = (str: string) => {
  if (str.startsWith("$")) {
    return handleEmbeddedI18n(str, t)
  }

  return toCapitalizedWords(str)
}

const activeSettings = computed(() => props.step.settings.filter((s) => settingActive(props.campaignLog, s)))

const isRecorded = (value: string) => props.campaignLog.keys.some((c) => c.key === value && c.scope === props.step.key)
/* By key. `includes` is reference equality, and the ChooseOption path passes the
   object straight from the JSON (so it matched) while the Option path builds a
   fresh one on every render (so it never did) -- an Option checkbox was always
   drawn unchecked however many times you ticked it. */
const isOption = (option: CampaignOption) =>
  props.campaignLog.options.some((o) => o.key === option.key)
const circled = (key: string, value: string) =>
  props.campaignLog.sets[key]?.entries.find((e) => e.value === value)?.tag === "Circled"
const crossedOut = (key: string, value: string) => props.campaignLog.sets[key]?.entries.find((e) => e.value === value)?.tag === "CrossedOut"
const chosenNum = (option: CampaignOption) => props.campaignLog.counts[option.key]
const inSet = function(key: string, value: string) {
  const set = props.campaignLog.sets[key]
  if (set) {
    return set.entries.find((e) => e.value === value) !== undefined
  }

  return false
}

/* How many of that supply the investigator holds. The list repeats, so this
   counts rather than tests membership. */
const supplyCount = (iid: string, supply: string) =>
  (props.campaignLog.supplies?.[iid] ?? []).filter((s) => s === supply).length
const metaNum = (metaKey: string, iid: string) =>
  ((props.campaignLog.meta?.[metaKey] as Record<string, number>) ?? {})[iid] ?? 0
const metaFlag = (metaKey: string, iid: string) =>
  ((props.campaignLog.meta?.[metaKey] as string[]) ?? []).includes(iid)
const metaInvestigator = (metaKey: string) => props.campaignLog.meta?.[metaKey] as string | undefined

const forceDisabled = (setting: CampaignSetting, option: ChooseKey) => {
  return anyForced(props.campaignLog, setting) && !isForcedKey(props.campaignLog, option)
}

</script>

<template>
  <div class="settings-group">
    <header><h3 class="title">{{ format(step.key) }}</h3></header>
    <div v-for="setting in activeSettings" :key="setting.key">
      <div v-if="setting.type === 'SetKey'">
        <div class="options">
          <input type="checkbox" :name="`${step.key}${setting.key}`" :id="`${step.key}${setting.key}`" @change.prevent="$emit('toggle:key', step, setting)" :checked="isRecorded(setting.ckey)" />
          <label :for="`${step.key}${setting.key}`">{{ format(setting.key) }}</label>
        </div>
      </div>
      <div v-else-if="setting.type === 'Option'">
        <div class="options">
          <input
            type="checkbox"
            :name="`${step.key}${setting.key}`"
            :id="`${step.key}${setting.key}`"
            @change.prevent="$emit('toggle:option', setting)"
            :checked="isOption({ key: setting.key, ckey: setting.ckey })"
          />
          <label :for="`${step.key}${setting.key}`">{{ format(setting.key) }}</label>
        </div>
      </div>
      <div v-else-if="setting.type === 'ForceKey'">
        <div class="options">
          <input type="checkbox" :name="`${step.key}${setting.key}`" :id="`${step.key}${setting.key}`" checked disabled />
          <label :for="`${step.key}${setting.key}`">{{ format(setting.key) }}</label>
        </div>
      </div>
      <div v-else-if="setting.type === 'ForceRecorded'">
        <div class="options">
          <input type="checkbox" :name="`${step.key}${setting.key}`" :id="`${step.key}${setting.key}`" checked disabled />
          <label :for="`${step.key}${setting.key}`">{{ format(setting.key) }}</label>
        </div>
      </div>
      <div v-else-if="setting.type === 'ChooseKey'">
        {{ format(setting.key) }}
        <div class="options">
          <template v-for="option in setting.content" :key="option.key">
            <input type="radio" :value="option.key" :name="`${step.key}${setting.key}`" :id="`${step.key}${setting.key}${option.key}`" @change.prevent="$emit('set:key', step, setting, option.key)" :checked="isRecorded(option.key)" :disabled="forceDisabled(setting, option)" />
            <label :for="`${step.key}${setting.key}${option.key}`">{{ format(option.key) }}</label>
          </template>
        </div>
      </div>
      <div v-else-if="setting.type === 'ChooseOption'">
        {{ format(setting.key) }}
        <div class="options">
          <template v-for="option in setting.content" :key="option.key">
            <input type="radio" :value="option.key" :name="`${step.key}${setting.key}`" :id="`${step.key}${setting.key}${option.key}`" @change.prevent="$emit('set:option', setting, option)" :checked="isOption(option)" />
            <label :for="`${step.key}${setting.key}${option.key}`">{{ format(option.key) }}</label>
          </template>
        </div>
      </div>
      <div v-else-if="setting.type === 'Record'">
        {{ format(setting.key) }}
        <div class="options">
          <!-- The guard covers the label too. With it on the input alone, an
               entry whose conditions no longer hold left its label behind: no
               checkbox, and the `input + label` styling no longer matched, so
               it drew as bare unclickable text in the middle of the list. -->
          <template v-for="option in setting.content" :key="option.key">
            <template v-if="settingActive(campaignLog, option)">
              <input
                type="checkbox"
                :name="`${step.key}${setting.key}${option.key}`"
                :id="`${step.key}${setting.key}${option.key}`"
                @change.prevent="$emit('toggle:record', setting, option.content)"
                :checked="inSet(setting.ckey ?? setting.key, option.content)"
              />
              <label :for="`${step.key}${setting.key}${option.key}`">
                {{ format(option.key) }}
              </label>
            </template>
          </template>
        </div>
      </div>
      <div v-else-if="setting.type === 'CrossOut'">
        {{ format(setting.key) }}
        <div class="options">
          <template v-for="option in setting.content" :key="option.key">
            <input type="checkbox" :name="`${step.key}${setting.key}${option.key}`" :id="`${step.key}${setting.key}${option.key}`" class="invert" @change.prevent="$emit('toggle:crossout', setting.key, option.content)" :checked="crossedOut(setting.key, option.content)"/>
            <label :for="`${step.key}${setting.key}${option.key}`">
              <s v-if="crossedOut(setting.key, option.content)">{{ format(option.key) }}</s>
              <span v-else>{{ format(option.key) }}</span>
            </label>
          </template>
        </div>
      </div>
      <div v-else-if="setting.type === 'ChooseNum'">
        {{ format(setting.key) }}
        <input
          type="number"
          :name="`${step.key}${setting.key}`"
          :id="`${step.key}${setting.key}`"
          :min="setting.min ? setting.min : 0"
          :max="setting.max"
          :value="chosenNum(setting)"
          @change.prevent="$emit('set:num', setting, parseInt(($event.target as HTMLInputElement)?.value || '0'))"
        />
      </div>
      <div v-else-if="setting.type === 'SetRecordable'" class="options">
        <input
          type="checkbox"
          :name="`${step.key}${setting.key}`"
          :id="`${step.key}${setting.key}`"
          @change.prevent="$emit('toggle:set', setting)"
          :checked="inSet(setting.ckey, setting.content)"
        />
        <label :for="`${step.key}${setting.key}`">{{ format(setting.key) }}</label>
      </div>
      <div v-else-if="setting.type === 'ChooseRecordable'">
        {{ format(setting.key) }}
        <div class="options">
          <template v-for="option in setting.content" :key="option.key">
            <input type="radio" :name="`${step.key}${setting.key}`" :id="`${step.key}${setting.key}${option.key}`" @change.prevent="$emit('set:record', setting, option.content)" :checked="inSet(setting.ckey, option.content)"/>
            <label :for="`${step.key}${setting.key}${option.key}`">{{ format(option.key) }}</label>
          </template>
        </div>
      </div>
      <div v-else-if="setting.type === 'InvestigatorSupplies'">
        {{ format(setting.key) }}
        <div v-for="i in investigators" :key="i.id" class="investigator-supplies">
          <span class="investigator-name">{{ i.name }}</span>
          <div class="supply-grid">
            <!-- input THEN a sibling label, which is the convention the rest of
                 this form uses: `input[type=checkbox]` is display:none and the
                 visible chip is `input[type=checkbox] + label`. Nesting the
                 input inside the label broke that sibling selector, so no
                 toggle rendered at all. -->
            <template v-for="option in setting.content" :key="option.key">
              <div v-if="(option.max ?? 1) === 1" class="supply">
                <input
                  type="checkbox"
                  :name="`${step.key}${setting.key}${i.id}${option.key}`"
                  :id="`${step.key}${setting.key}${i.id}${option.key}`"
                  :checked="supplyCount(i.id, option.content) > 0"
                  @change.prevent="$emit('set:supply', i.id, option.content, ($event.target as HTMLInputElement).checked ? 1 : 0)"
                />
                <label :for="`${step.key}${setting.key}${i.id}${option.key}`">{{ format(option.key) }}</label>
              </div>
              <!-- The three that stack get a count: "three Provisions" is an
                   ordinary purchase. -->
              <div v-else class="supply supply--many">
                <input
                  type="number"
                  min="0"
                  :max="option.max"
                  :id="`${step.key}${setting.key}${i.id}${option.key}`"
                  :value="supplyCount(i.id, option.content)"
                  @change.prevent="$emit('set:supply', i.id, option.content, parseInt(($event.target as HTMLInputElement)?.value || '0'))"
                />
                <label :for="`${step.key}${setting.key}${i.id}${option.key}`">{{ format(option.key) }}</label>
              </div>
            </template>
          </div>
        </div>
      </div>
      <div v-else-if="setting.type === 'InvestigatorMetaNum'">
        {{ format(setting.key) }}
        <div v-for="i in investigators" :key="i.id" class="investigator-row">
          <span class="investigator-name">{{ i.name }}</span>
          <input
            type="number"
            :min="setting.min ?? 0"
            :max="setting.max"
            :value="metaNum(setting.metaKey, i.id)"
            @change.prevent="$emit('set:metaNum', setting.metaKey, i.id, parseInt(($event.target as HTMLInputElement)?.value || '0'))"
          />
        </div>
      </div>
      <div v-else-if="setting.type === 'InvestigatorMetaFlag'">
        {{ format(setting.key) }}
        <div class="options">
          <template v-for="i in investigators" :key="i.id">
            <input type="checkbox" :name="`${step.key}${setting.key}${i.id}`" :id="`${step.key}${setting.key}${i.id}`" @change.prevent="$emit('toggle:metaFlag', setting.metaKey, i.id)" :checked="metaFlag(setting.metaKey, i.id)" />
            <label :for="`${step.key}${setting.key}${i.id}`">{{ i.name }}</label>
          </template>
        </div>
      </div>
      <div v-else-if="setting.type === 'ChooseInvestigatorMeta'">
        {{ format(setting.key) }}
        <div class="options">
          <template v-for="i in investigators" :key="i.id">
            <input type="radio" :name="`${step.key}${setting.key}`" :id="`${step.key}${setting.key}${i.id}`" @change.prevent="$emit('set:metaInvestigator', setting.metaKey, i.id)" :checked="metaInvestigator(setting.metaKey) === i.id" />
            <label :for="`${step.key}${setting.key}${i.id}`">{{ i.name }}</label>
          </template>
        </div>
      </div>
      <div v-else-if="setting.type === 'CircleRecordable'">
        {{ format(setting.key) }}
        <div class="options">
          <template v-for="option in setting.content" :key="option.key">
            <input type="radio" :name="`${step.key}${setting.key}`" :id="`${step.key}${setting.key}${option.key}`" @change.prevent="$emit('circle:record', setting, option.content)" :checked="circled(setting.ckey, option.content)"/>
            <label :for="`${step.key}${setting.key}${option.key}`">{{ format(option.key) }}</label>
          </template>
        </div>
      </div>
      <div v-else-if="setting.type === 'ChooseRecordables'">
        {{ format(setting.key) }}
        <div class="options">
          <template v-for="option in setting.content" :key="option.key">
            <input type="checkbox" :name="`${step.key}${setting.key}`" :id="`${step.key}${setting.key}${option.key}`" @change.prevent="$emit('set:record', setting, option.content)" :checked="inSet(setting.ckey, option.content)"/>
            <label :for="`${step.key}${setting.key}${option.key}`">{{ format(option.key) }}</label>
          </template>
        </div>
      </div>
    </div>
  </div>
</template>

<style scoped>
/* A nineteen-item supply list per seat does not fit a flex row, so it gets a
   grid that reflows instead of one long wrapping line. */
.investigator-supplies {
  margin-block: 8px;
}

.supply-grid {
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(11em, 1fr));
  gap: 2px 10px;
  margin-top: 2px;
}

.supply {
  display: flex;
  align-items: center;
  gap: 6px;
  font-size: 0.9em;

  label {
    flex: 1;
    text-align: center;
    cursor: pointer;
  }
}

.supply--many {
  input {
    width: 3.5em;
  }
  label {
    text-align: left;
  }
}

/* One row per seat for the per-investigator controls, so a long supply list
   stays readable and the name it belongs to is never ambiguous. */
.investigator-row {
  display: flex;
  align-items: baseline;
  gap: 10px;
  flex-wrap: wrap;
  margin-block: 4px;
}

.investigator-name {
  flex: 0 0 10em;
  color: rgba(255, 255, 255, 0.6);
  font-variant: small-caps;
}

@media (max-width: 800px) {
  .investigator-name {
    flex-basis: 100%;
  }
}

.settings-group {
  background: rgba(255, 255, 255, 0.1);
  padding: 10px;
  margin-bottom: 10px;
  border-radius: 5px;
  header {
    h3 {
      padding: 0;
      margin: 0;
      text-transform: uppercase;
      color: rgba(255, 255, 255, 0.3) !important;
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

input[type=radio]:disabled + label {
  background: #999;
  color: var(--neutral-dark);
  text-decoration: line-through;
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
</style>
