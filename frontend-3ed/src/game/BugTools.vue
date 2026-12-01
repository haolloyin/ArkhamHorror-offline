<script setup lang="ts">
import { ref, watch } from 'vue'
import * as api from '@/api'
import { useGame } from '@/game/context'

const ctx = useGame()
const dialog = ref<HTMLDialogElement | null>(null)
const title = ref('')
const description = ref('')
const blocking = ref(false)
const busy = ref(false)
const failure = ref('')
const filed = ref<number | null>(null)

/* Opened from here, or from the error banner with what went wrong already in
 * the description -- see `reportError` on the game context. */
watch(
  () => ctx.bugOpen.value,
  (open) => {
    if (!open) return
    if (ctx.bugPrefill.value) description.value = ctx.bugPrefill.value
    ctx.bugPrefill.value = ''
    failure.value = ''
    dialog.value?.showModal()
  },
)

function close() {
  ctx.bugOpen.value = false
  dialog.value?.close()
}

function download(data: unknown) {
  const url = URL.createObjectURL(new Blob([JSON.stringify(data)], { type: 'application/json' }))
  const a = document.createElement('a')
  a.href = url
  a.download = `ah3e-debug-${ctx.tableId}.json`
  a.click()
  URL.revokeObjectURL(url)
}

async function save() {
  try {
    download(await api.exportTable(ctx.tableId))
  } catch (e) {
    ctx.error.value = api.errorText(e)
  }
}

/* One call. The server takes the export itself and writes the table's name, its
 * version and the export's URL onto the report, so what lands on the tracker is
 * shaped exactly like a card-game report -- and the export stays admin-only
 * rather than being a link in a body anyone signed in can read. */
async function file() {
  busy.value = true
  failure.value = ''
  try {
    const { report } = await api.fileBug(ctx.tableId, {
      kind: 'bug',
      title: title.value,
      body: description.value,
      blocking: blocking.value,
    })
    title.value = ''
    description.value = ''
    blocking.value = false
    filed.value = report.number
    close()
  } catch (e) {
    /* In the dialog, beside the fields that still hold what they wrote. The
     * error banner is across the screen in the question area, which is no use
     * to somebody looking at this form. */
    failure.value = api.errorText(e)
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <button id="debugExport" class="undo-btn" title="Download this table as a debug file" @click="save">Export</button>
  <button id="fileBug" class="undo-btn" title="Report a bug with this game attached" @click="ctx.openBug()">
    Bug
  </button>
  <dialog ref="dialog" class="bug-dialog" @close="ctx.bugOpen.value = false">
    <form @submit.prevent="file">
      <h2>File a bug</h2>
      <p>The game state is uploaded with the report, so the bug can be reproduced.</p>
      <p class="waiting">Replies come back under Reports, here.</p>
      <p v-if="failure" class="err">{{ failure }}</p>
      <input v-model="title" required placeholder="What went wrong, in a line" />
      <textarea v-model="description" required rows="5" placeholder="What you did, and what you expected"></textarea>
      <label class="bug-check">
        <input v-model="blocking" type="checkbox" :disabled="busy" />
        This is stopping us playing
      </label>
      <div class="bug-buttons">
        <button class="primary" type="submit" :disabled="busy">{{ busy ? 'Filing…' : 'Submit' }}</button>
        <button type="button" @click="close">Cancel</button>
      </div>
    </form>
  </dialog>
  <dialog :open="filed !== null" class="bug-dialog">
    <h2>Bug filed</h2>
    <p>Filed as report #{{ filed }}.</p>
    <div class="bug-buttons">
      <RouterLink v-if="filed !== null" class="button-like primary" :to="`/reports/${filed}`">
        Open the report
      </RouterLink>
      <button type="button" @click="filed = null">Close</button>
    </div>
  </dialog>
</template>
