<script setup lang="ts">
import { ref } from 'vue'
import * as api from '@/api'
import { useGame } from '@/game/context'

const ctx = useGame()
const dialog = ref<HTMLDialogElement | null>(null)
const title = ref('')
const description = ref('')
const busy = ref(false)
const filed = ref<number | null>(null)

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

async function file() {
  busy.value = true
  try {
    const { url } = await api.fileBug(ctx.tableId)
    /* `product: '3ed'` is what puts this on third edition's board rather than
     * the card game's -- `createReport` sends it. The table and its export go
     * in the text because `gameId` on a report is an Arkham game and a 3e
     * table is not one. */
    const { report } = await api.createReport({
      kind: 'bug',
      title: title.value,
      body: `${description.value}\n\ntable: ${window.location.href}\nfile: ${url}`,
    })
    title.value = ''
    description.value = ''
    filed.value = report.number
    dialog.value?.close()
  } catch (e) {
    ctx.error.value = api.errorText(e)
  } finally {
    busy.value = false
  }
}
</script>

<template>
  <button id="debugExport" class="undo-btn" title="Download this table as a debug file" @click="save">Export</button>
  <button id="fileBug" class="undo-btn" title="Report a bug with this game attached" @click="dialog?.showModal()">
    Bug
  </button>
  <dialog ref="dialog" class="bug-dialog">
    <form @submit.prevent="file">
      <h2>File a bug</h2>
      <p>The game state is uploaded with the report, so the bug can be reproduced.</p>
      <p class="waiting">Replies come back under Reports, here.</p>
      <input v-model="title" required placeholder="What went wrong, in a line" />
      <textarea v-model="description" required rows="5" placeholder="What you did, and what you expected"></textarea>
      <div class="bug-buttons">
        <button class="primary" type="submit" :disabled="busy">{{ busy ? 'Uploading…' : 'Submit' }}</button>
        <button type="button" @click="dialog?.close()">Cancel</button>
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
