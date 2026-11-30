<script setup lang="ts">
/* Third edition's tracker: the bugs and feature requests filed from this app.
 *
 * The tracker itself is the main site's -- one table, one numbering, one
 * conversation per report -- and this is a second window onto the part of it
 * that is third edition's. A player who files a bug from a table should not
 * have to leave for another site to find out what came of it, which is the
 * whole reason this page exists rather than a link out.
 *
 * Two lists, because they answer different questions: yours is "what happened
 * to the thing I said", and the rest is "has anyone else already said it".
 */
import { computed, onMounted, ref } from 'vue'
import * as api from '@/api'
import { user } from '@/session'
import type { Report } from '@/types'

const mine = ref<Report[]>([])
const others = ref<Report[]>([])
const loading = ref(true)
const error = ref('')
const showClosed = ref(false)

const filing = ref(false)
const kind = ref<'bug' | 'feature'>('bug')
const title = ref('')
const body = ref('')
const busy = ref(false)
const filed = ref<number | null>(null)

const CLOSED = ['done', 'declined', 'duplicate']
const isClosed = (r: Report) => CLOSED.includes(r.status)

/* Columns as a player reads them. The board's own names are written for
 * whoever is working the card; these are written for whoever is waiting on
 * it. */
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
const statusWord = (r: Report) => STATUS_WORDS[r.status] ?? r.status

const shownMine = computed(() => (showClosed.value ? mine.value : mine.value.filter((r) => !isClosed(r))))
const unread = computed(() => mine.value.filter((r) => r.unread).length)

async function load() {
  loading.value = true
  try {
    /* Everything, not just the open ones: "your bug is fixed" is the most
     * useful thing the tracker can say, and it is only ever said about a
     * closed report. */
    const [ours, all] = await Promise.all([api.myReports(), api.listReports({ status: 'all' })])
    mine.value = ours
    const ids = new Set(ours.map((r) => r.id))
    others.value = all.reports.filter((r) => !ids.has(r.id) && !isClosed(r))
    error.value = ''
  } catch (e) {
    error.value = api.errorText(e)
  } finally {
    loading.value = false
  }
}

async function file() {
  busy.value = true
  try {
    const { report } = await api.createReport({ kind: kind.value, title: title.value, body: body.value })
    title.value = ''
    body.value = ''
    filing.value = false
    filed.value = report.number
    await load()
  } catch (e) {
    error.value = api.errorText(e)
  } finally {
    busy.value = false
  }
}

const when = (iso: string) => new Date(iso).toLocaleDateString()

onMounted(load)
</script>

<template>
  <header>
    <h1>Arkham Horror 3e</h1>
    <RouterLink class="button-like" to="/">Games</RouterLink>
    <span style="flex: 1"></span>
    <span v-if="user" class="pill">{{ user.username }}</span>
  </header>

  <div class="screen">
    <div class="rep-hero">
      <div>
        <h2>Reports</h2>
        <p class="sub">Bugs and requests for third edition. Replies arrive here.</p>
      </div>
      <button class="primary" @click="filing = !filing">{{ filing ? 'Cancel' : 'File a report' }}</button>
    </div>

    <p v-if="error" class="err">{{ error }}</p>

    <p v-if="filed !== null" class="notice">
      Filed as
      <RouterLink :to="`/reports/${filed}`">report #{{ filed }}</RouterLink>.
      <button class="log-close" aria-label="Dismiss" @click="filed = null">✕</button>
    </p>

    <form v-if="filing" class="rep-form" @submit.prevent="file">
      <div class="rep-kinds">
        <label><input v-model="kind" type="radio" value="bug" /> Bug</label>
        <label><input v-model="kind" type="radio" value="feature" /> Feature request</label>
      </div>
      <input v-model="title" required maxlength="200" placeholder="What happened, in a line" />
      <textarea v-model="body" required rows="6" placeholder="What you did, and what you expected"></textarea>
      <!-- Filing from a table attaches the game; this form cannot, so say so
           rather than let somebody wonder why their bug was unreproducible. -->
      <p class="waiting">
        To attach the game state, file from the table instead — the Bug button beside Export.
      </p>
      <button class="primary" type="submit" :disabled="busy">{{ busy ? 'Filing…' : 'File it' }}</button>
    </form>

    <section class="lobby-section">
      <div class="rep-head">
        <h2>Yours<span v-if="unread" class="rep-news">{{ unread }}</span></h2>
        <label class="rep-toggle"><input v-model="showClosed" type="checkbox" /> Show finished</label>
      </div>
      <p v-if="loading" class="waiting">Loading…</p>
      <p v-else-if="!shownMine.length" class="waiting">
        {{ mine.length ? 'Nothing open.' : "You haven't filed anything yet." }}
      </p>
      <ul v-else class="table-list">
        <li v-for="r in shownMine" :key="r.id" class="table-row">
          <RouterLink class="rep-link" :to="`/reports/${r.number}`">
            <span class="rep-title">{{ r.title }}</span>
            <span class="rep-meta">
              <span class="tag">{{ statusWord(r) }}</span>
              <span class="waiting">#{{ r.number }} · {{ when(r.updatedAt) }}</span>
              <span v-if="r.comments" class="waiting">{{ r.comments }} repl{{ r.comments === 1 ? 'y' : 'ies' }}</span>
            </span>
          </RouterLink>
          <span v-if="r.unread" class="rep-dot" title="Something has happened since you last looked">●</span>
        </li>
      </ul>
    </section>

    <section class="lobby-section">
      <h2>Everything else open</h2>
      <p v-if="loading" class="waiting">Loading…</p>
      <p v-else-if="!others.length" class="waiting">Nothing else is open.</p>
      <ul v-else class="table-list">
        <li v-for="r in others" :key="r.id" class="table-row">
          <RouterLink class="rep-link" :to="`/reports/${r.number}`">
            <span class="rep-title">{{ r.title }}</span>
            <span class="rep-meta">
              <span class="tag">{{ statusWord(r) }}</span>
              <span class="waiting">#{{ r.number }} · {{ r.author ?? 'someone' }} · {{ when(r.updatedAt) }}</span>
            </span>
          </RouterLink>
        </li>
      </ul>
    </section>
  </div>
</template>

<style scoped>
.rep-hero {
  align-items: flex-start;
  display: flex;
  gap: 14px;
  justify-content: space-between;
  margin-bottom: 16px;
}

/* At phone width the button has no room beside two lines of blurb and wraps
   its own label; stacking gives it a line of its own instead. */
@media (max-width: 480px) {
  .rep-hero {
    align-items: stretch;
    flex-direction: column;
  }
}

.rep-head {
  align-items: baseline;
  display: flex;
  gap: 12px;
  justify-content: space-between;
}

.rep-toggle {
  color: var(--muted);
  font-size: 13px;
}

/* The count of what has news, next to the heading it is news about. */
.rep-news {
  background: var(--accent);
  border-radius: 999px;
  color: #fff;
  font-size: 12px;
  margin-left: 8px;
  padding: 1px 7px;
  vertical-align: middle;
}

.rep-form {
  display: grid;
  gap: 8px;
  margin-bottom: 16px;
}

.rep-form input[type='text'],
.rep-form input:not([type]),
.rep-form textarea {
  background: var(--bg);
  border: 1px solid var(--line);
  border-radius: 6px;
  color: var(--ink);
  font: inherit;
  padding: 8px 10px;
  width: 100%;
}

.rep-kinds {
  display: flex;
  gap: 16px;
}

.rep-kinds label {
  align-items: center;
  display: inline-flex;
  gap: 6px;
}

.rep-link {
  color: inherit;
  display: grid;
  flex: 1;
  gap: 4px;
  min-width: 0;
  text-decoration: none;
}

.rep-title {
  font-weight: 600;
}

.rep-meta {
  align-items: center;
  display: flex;
  flex-wrap: wrap;
  font-size: 12px;
  gap: 8px;
}

.rep-dot {
  color: var(--accent);
  font-size: 12px;
}
</style>
