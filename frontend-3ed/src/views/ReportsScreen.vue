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
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import * as api from '@/api'
import { user } from '@/session'
import type { Report, TableSummary } from '@/types'

const mine = ref<Report[]>([])
const others = ref<Report[]>([])
const loading = ref(true)
const error = ref('')
const showClosed = ref(false)

const filing = ref(false)
const kind = ref<'bug' | 'feature'>('bug')
const title = ref('')
const body = ref('')
const blocking = ref(false)
const tableId = ref('')
const myTables = ref<TableSummary[]>([])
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

/* "Has this been said already?" -- asked while it can still change what they
 * do, rather than answered with a duplicate marker three days later. Fed by the
 * title and the description together, and ranked by the server, which is the
 * only side that can see the reports this account has never opened. Only ever a
 * suggestion: nothing here disables the form. */
const MIN_TYPED = 8
const DEBOUNCE_MS = 400
const similar = ref<Report[]>([])
const dismissed = ref(false)
const suggestions = computed(() => (dismissed.value ? [] : similar.value))

/* Dropped responses rather than cancelled requests: a search that comes back
 * after the one for what is now in the box would otherwise overwrite it. */
let newest = 0
let pending: ReturnType<typeof setTimeout> | null = null

watch([title, body], () => {
  const q = `${title.value} ${body.value}`.trim()
  if (pending) clearTimeout(pending)
  if (q.length < MIN_TYPED) {
    similar.value = []
    return
  }
  pending = setTimeout(async () => {
    const mark = ++newest
    try {
      const found = await api.similarReports(q)
      if (mark === newest) similar.value = found
    } catch {
      if (mark === newest) similar.value = []
    }
  }, DEBOUNCE_MS)
})

onBeforeUnmount(() => {
  if (pending) clearTimeout(pending)
})

/* Filing with a table chosen goes through that table's own endpoint, which is
 * what attaches the game: the server takes the export and writes the table's
 * name, version and export URL onto the report. Without one it is an ordinary
 * report about nothing in particular. */
async function file() {
  busy.value = true
  try {
    const report = tableId.value
      ? await api.fileBug(tableId.value, {
          kind: kind.value,
          title: title.value,
          body: body.value,
          blocking: kind.value === 'bug' ? blocking.value : false,
        })
      : await api.createReport({
          kind: kind.value,
          title: title.value,
          body: body.value,
          blocking: kind.value === 'bug' ? blocking.value : false,
        })
    title.value = ''
    body.value = ''
    blocking.value = false
    tableId.value = ''
    similar.value = []
    dismissed.value = false
    filing.value = false
    filed.value = report.report.number
    await load()
  } catch (e) {
    error.value = api.errorText(e)
  } finally {
    busy.value = false
  }
}

const when = (iso: string) => new Date(iso).toLocaleDateString()

/* The tables this account is at, so a report filed from here can still carry
 * one. Quietly: a report with no game attached is worth much more than no
 * report, so a table list that will not load must not stop the form. */
async function loadTables() {
  try {
    myTables.value = (await api.listTables()).mine
  } catch {
    myTables.value = []
  }
}

onMounted(() => {
  void load()
  void loadTables()
})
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

      <section v-if="suggestions.length" class="rep-similar">
        <div class="rep-similar-head">
          <h3>Already reported?</h3>
          <button type="button" class="log-close" aria-label="Dismiss" @click="dismissed = true">✕</button>
        </div>
        <p class="waiting">If one of these is your bug, add to it instead — it keeps the thread in one place.</p>
        <ul>
          <li v-for="r in suggestions" :key="r.id">
            <RouterLink :to="`/reports/${r.number}`">#{{ r.number }} {{ r.title }}</RouterLink>
            <span class="tag">{{ statusWord(r) }}</span>
          </li>
        </ul>
      </section>

      <!-- The game state is what makes a bug reproducible, so it is offered
           here too rather than only from the table's own Bug button. -->
      <label v-if="myTables.length" class="rep-field">
        <span>The table it happened at</span>
        <select v-model="tableId">
          <option value="">Not about one game</option>
          <option v-for="t in myTables" :key="t.id" :value="t.id">{{ t.name }}</option>
        </select>
        <em class="waiting">Choosing one uploads that table's state with the report, so it can be reproduced.</em>
      </label>

      <label v-if="kind === 'bug'" class="bug-check">
        <input v-model="blocking" type="checkbox" :disabled="busy" />
        This is stopping us playing
      </label>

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

/* Suggestions, not a warning: bordered rather than coloured, because plenty of
   reports that look alike are not the same bug. */
.rep-similar {
  border: 1px solid var(--line);
  border-radius: 8px;
  margin-bottom: 8px;
  padding: 10px 12px;
}

.rep-similar-head {
  align-items: baseline;
  display: flex;
  gap: 10px;
  justify-content: space-between;
}

.rep-similar h3 {
  font-size: 14px;
  margin: 0 0 4px;
}

.rep-similar ul {
  display: grid;
  gap: 6px;
  list-style: none;
  margin: 8px 0 0;
  padding: 0;
}

.rep-similar li {
  align-items: baseline;
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
}

.rep-field {
  display: grid;
  gap: 4px;
  margin-bottom: 8px;
}

.rep-field > span {
  font-size: 13px;
}

.rep-field em {
  font-size: 12px;
  font-style: normal;
}
</style>
