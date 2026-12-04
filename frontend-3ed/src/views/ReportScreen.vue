<script setup lang="ts">
/* One report, and the conversation on it.
 *
 * Replies and column moves are one stream rather than a record with a
 * changelog beside it, because that is how it reads: "moved to Being worked
 * on" is an answer to the question above it as much as any sentence is.
 *
 * The report is marked seen on arrival, which is the whole of what unread
 * means here and on the main site's nav badge.
 */
import { computed, onMounted, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import * as api from '@/api'
import { user } from '@/session'
import type { ReportDetail } from '@/types'

const route = useRoute()
const number = computed(() => Number(route.params.number))

const detail = ref<ReportDetail | null>(null)
const loading = ref(true)
const error = ref('')
const reply = ref('')
const sending = ref(false)

const CLOSED = ['done', 'declined', 'duplicate']
const closed = computed(() => !!detail.value && CLOSED.includes(detail.value.report.status))

/* How much was played after the report went in. The export is a snapshot, so a
 * table that has moved on is a fix aimed at a state nobody is in any more --
 * worth saying rather than leaving to be discovered. */
const playedOn = computed(() => {
  const game = detail.value?.report.game
  if (!game || game.step === null || game.currentStep === null) return null
  const since = game.currentStep - game.step
  return since > 0 ? since : null
})

const STATUS_WORDS: Record<string, string> = {
  new: 'New',
  todo: 'To do',
  'in-progress': 'Being worked on',
  'ready-for-deploy': 'Fixed, not yet live',
  'pending-deploy': 'Going live',
  blocked: 'Blocked',
  done: 'Done',
  declined: 'Declined',
  duplicate: 'Duplicate',
}
const word = (status: string | null) => (status ? (STATUS_WORDS[status] ?? status) : '')

async function load() {
  loading.value = true
  try {
    detail.value = await api.getReport(number.value)
    error.value = ''
    // Reading it is what clears the mark; nothing else does.
    void api.markReportSeen(number.value)
  } catch (e) {
    error.value = api.errorText(e)
  } finally {
    loading.value = false
  }
}

async function send() {
  const body = reply.value.trim()
  if (!body) return
  sending.value = true
  try {
    /* A reply on a closed report reopens it: somebody writing on something
     * that was finished is saying it is not, and the server makes the reply
     * and the move one request so they cannot land out of order. */
    detail.value = closed.value
      ? await api.reopenReport(number.value, body)
      : await api.commentOnReport(number.value, body)
    reply.value = ''
    error.value = ''
  } catch (e) {
    error.value = api.errorText(e)
  } finally {
    sending.value = false
  }
}

const when = (iso: string) => new Date(iso).toLocaleString()

onMounted(load)
// The list links between reports, so the number can change without remounting.
watch(number, load)
</script>

<template>
  <header>
    <h1>Arkham Horror 3e</h1>
    <RouterLink class="button-like" to="/reports">Reports</RouterLink>
    <span style="flex: 1"></span>
    <span v-if="user" class="pill">{{ user.username }}</span>
  </header>

  <div class="screen">
    <p v-if="loading" class="waiting">Loading…</p>
    <p v-else-if="error && !detail" class="err">{{ error }}</p>

    <template v-else-if="detail">
      <h2>{{ detail.report.title }}</h2>
      <p class="sub">
        <span class="tag">{{ word(detail.report.status) }}</span>
        #{{ detail.report.number }} ·
        {{ detail.report.kind === 'feature' ? 'Feature request' : 'Bug' }} ·
        {{ detail.report.author ?? 'someone' }} · {{ when(detail.report.createdAt) }}
      </p>

      <article class="rep-body">{{ detail.body }}</article>

      <!-- The table it was filed from. `tableId` and `exportUrl` only arrive
           for an admin -- an export is the whole game state -- so for everyone
           else this is the table's name and how far it had got. -->
      <section v-if="detail.report.game" class="rep-game">
        <span v-if="detail.report.game.name" class="rep-game-name">{{ detail.report.game.name }}</span>
        <span v-if="detail.report.game.step !== null" class="waiting">
          filed at version {{ detail.report.game.step }}
          <template v-if="playedOn"> · {{ playedOn }} more since</template>
        </span>
        <RouterLink v-if="detail.report.game.tableId" :to="`/tables/${detail.report.game.tableId}`" class="tag">
          Open the table
        </RouterLink>
        <a v-if="detail.report.game.exportUrl" :href="detail.report.game.exportUrl" rel="noreferrer" target="_blank" class="tag">
          Download the export
        </a>
      </section>

      <section class="rep-log">
        <p v-if="!detail.log.length" class="waiting">No replies yet.</p>
        <div v-for="entry in detail.log" :key="entry.id" class="rep-entry" :class="{ move: entry.kind === 'status' }">
          <template v-if="entry.kind === 'status'">
            <p class="rep-move">
              <strong>{{ entry.author ?? 'someone' }}</strong> moved this to
              <span class="tag">{{ word(entry.status) }}</span>
              <span class="waiting">· {{ when(entry.createdAt) }}</span>
            </p>
          </template>
          <template v-else>
            <p class="rep-who">
              <strong>{{ entry.author ?? 'someone' }}</strong>
              <span v-if="entry.admin" class="tag">dev</span>
              <span class="waiting">· {{ when(entry.createdAt) }}</span>
            </p>
            <p class="rep-said">{{ entry.body }}</p>
          </template>
        </div>
      </section>

      <p v-if="error" class="err">{{ error }}</p>

      <form class="rep-reply" @submit.prevent="send">
        <textarea
          v-model="reply"
          rows="4"
          :placeholder="closed ? 'This is still happening because…' : 'Add a reply'"
        ></textarea>
        <button class="primary" type="submit" :disabled="sending || !reply.trim()">
          {{ sending ? 'Sending…' : closed ? 'Reply and reopen' : 'Reply' }}
        </button>
      </form>
    </template>
  </div>
</template>

<style scoped>
/* Whitespace kept: a bug report is steps on their own lines, and a paragraph
   of them run together is a report nobody can follow. */
.rep-body,
.rep-said {
  margin: 0;
  white-space: pre-wrap;
  word-break: break-word;
}

.rep-body {
  background: var(--panel);
  border: 1px solid var(--line);
  border-radius: 8px;
  margin-bottom: 16px;
  padding: 12px 14px;
}

/* The table it came from. A line rather than a panel: it is a fact about the
   report, not another thing to read. */
.rep-game {
  align-items: baseline;
  display: flex;
  flex-wrap: wrap;
  font-size: 13px;
  gap: 10px;
  margin-bottom: 16px;
}

.rep-game-name {
  font-weight: 600;
}

.rep-game a.tag,
.rep-game .tag {
  text-decoration: none;
}

.rep-log {
  display: grid;
  gap: 10px;
  margin-bottom: 16px;
}

.rep-entry {
  border: 1px solid var(--line);
  border-radius: 8px;
  padding: 10px 12px;
}

/* A move is one line of record, not something somebody wrote, so it gets no
   box of its own to sit in. */
.rep-entry.move {
  background: none;
  border: none;
  padding: 2px 2px 2px 0;
}

.rep-who,
.rep-move {
  align-items: center;
  display: flex;
  flex-wrap: wrap;
  font-size: 13px;
  gap: 6px;
  margin: 0 0 6px;
}

.rep-move {
  margin: 0;
}

.rep-reply {
  display: grid;
  gap: 8px;
  justify-items: start;
}

.rep-reply textarea {
  background: var(--bg);
  border: 1px solid var(--line);
  border-radius: 6px;
  color: var(--ink);
  font: inherit;
  padding: 8px 10px;
  width: 100%;
}
</style>
