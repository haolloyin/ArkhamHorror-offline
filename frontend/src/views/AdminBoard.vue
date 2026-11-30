<script setup lang="ts">
/* The board that replaced the GitHub project.
 *
 * Two boards, not one: a bug and a feature request are different work and the
 * same column means a different thing on each, so they are never mixed. The
 * kind is in the URL, so a board is a link.
 *
 * Columns are the server's `reportStatuses`, in its order, so adding one is a
 * backend change and this page follows.
 *
 * A card moves two ways and both end in the same call: dragged, and through the
 * card's own menu. The menu is not a fallback bolted on afterwards -- it is the
 * only one of the two that works on a phone and from a keyboard.
 *
 * A drop sends the destination column in its new order and the server rewrites
 * the positions from 1, so the same drop twice is the same column.
 *
 * There is no socket on this page: the board re-reads itself once a minute,
 * and again whenever the tab is come back to, so one left open all afternoon
 * is not quietly answering for lunchtime.
 */
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import { useI18n } from 'vue-i18n'
import { OnClickOutside } from '@vueuse/components'
import * as Api from '@/arkham/api'
import ReportStatusTag from '@/components/ReportStatusTag.vue'

const { t } = useI18n()
const route = useRoute()

const board = ref<Api.ReportBoard | null>(null)
const loading = ref(true)
const failed = ref(false)
const working = ref(false)
const showClosed = ref(false)
const menuFor = ref<string | null>(null)

const kind = computed<Api.ReportKind>(() => (route.params.kind === 'feature' ? 'feature' : 'bug'))

/* Which game's board this is. Carried by the route rather than a control on
 * the page, so the two boards are two addresses: a link to a third edition
 * card lands on the board that card is actually on, and a reload stays where
 * it was. `AdminBoard3ed` is the same component under a second path -- the
 * boards differ in which rows they read, and in nothing else. */
const product = computed<Api.ReportProduct>(() => (route.meta.product === '3ed' ? '3ed' : 'lcg'))

/* The route to stay on when switching bugs/features, so changing tab does not
 * silently move between games. */
const boardRoute = computed(() => (product.value === '3ed' ? 'AdminBoard3ed' : 'AdminBoard'))

const PRODUCTS = ['lcg', '3ed'] as Api.ReportProduct[]
const routeFor = (which: Api.ReportProduct) => (which === '3ed' ? 'AdminBoard3ed' : 'AdminBoard')

/* The column that "deployed" empties. Named rather than written into the
 * template twice, since the button and what it acts on must agree. */
const DEPLOYING = 'pending-deploy'

// --- what order a column is in ---------------------------------------------

/* The board is hand-ordered -- a drop writes every card's position -- but a
 * hand-ordered column is only worth the hand that ordered it, and the column
 * nobody has touched is the one that matters: the oldest report in it is the
 * one that has been waiting longest, and it was at the bottom.
 *
 * So the board opens oldest first, and `manual` is what the hand-ordering
 * became: one choice among four rather than the only one. Dragging a card
 * switches back to it, because a drop is an order and there is nowhere else to
 * put one.
 *
 * Kept per browser rather than in the address: the two boards and both tabs
 * are already addresses, and a sort is how one person reads them, not which
 * cards those are. The rail's link carries no query, so a sort in one would be
 * lost on the way in every time. */
const SORTS = ['oldest', 'newest', 'recent', 'manual'] as const
type BoardSort = (typeof SORTS)[number]

const SORT_KEY = 'arkham-board-sort'

const storedSort = (): BoardSort => {
  try {
    const saved = localStorage.getItem(SORT_KEY)
    if (saved && (SORTS as readonly string[]).includes(saved)) return saved as BoardSort
  } catch {
    /* Private windows and blocked site data both throw here; the default is a
       perfectly good answer. */
  }
  return 'oldest'
}

const sort = ref<BoardSort>(storedSort())

watch(sort, (value) => {
  try {
    localStorage.setItem(SORT_KEY, value)
  } catch {
    /* Remembering it is a convenience, not the feature. */
  }
})

/* Filed, not updated: `createdAt` is when it was reported, which is what
 * "oldest" means to whoever is working the queue. The number breaks a tie --
 * two reports can share a timestamp, and a column that reshuffles equal cards
 * on every poll is a column that cannot be read. */
const filedAt = (report: Api.Report) => {
  const at = Date.parse(report.createdAt)
  return Number.isNaN(at) ? 0 : at
}

const changedAt = (report: Api.Report) => {
  const at = Date.parse(report.updatedAt)
  return Number.isNaN(at) ? filedAt(report) : at
}

const byOldest = (a: Api.Report, b: Api.Report) => filedAt(a) - filedAt(b) || a.number - b.number

const inSortOrder = (cards: Api.Report[]): Api.Report[] => {
  switch (sort.value) {
    /* Already in it: the server sends the board by position. */
    case 'manual':
      return cards
    case 'oldest':
      return [...cards].sort(byOldest)
    case 'newest':
      return [...cards].sort((a, b) => byOldest(b, a))
    case 'recent':
      return [...cards].sort((a, b) => changedAt(b) - changedAt(a) || b.number - a.number)
  }
}

/* `quiet` is a poll rather than an opening read: a poll that fails leaves the
 * board that is already on screen alone, because a minute-old board is a
 * better answer than an error message, and the next tick will say so if the
 * server really is gone. The first read has nothing to fall back on, so it
 * still reports. */
const load = async ({ quiet = false } = {}) => {
  try {
    board.value = await Api.fetchReportBoard(product.value)
    failed.value = false
    pruneSelection()
  } catch {
    if (!quiet || !board.value) failed.value = true
  } finally {
    loading.value = false
  }
}

// --- re-reading the board on its own ---------------------------------------

/* New cards, new comments and anything moved from the report pages or by a
 * skill all arrive the same way: the one GET this page opens with, again. One
 * read a minute is cheaper than the habit of reloading by hand, and it is the
 * difference between a tracker and a screenshot of one.
 *
 * A chain of timeouts rather than an interval, so a slow read delays the next
 * one instead of overlapping it. */
const REFRESH_EVERY = 60_000

/* A tick skipped because something was in hand comes back round quickly
 * instead of waiting out another whole minute: a menu held open for fifty
 * seconds would otherwise cost two minutes of staleness for a gesture that
 * only wanted one. */
const RETRY_SOON = 5_000
let refreshTimer: ReturnType<typeof setTimeout> | null = null

/* Nothing is pulled out from under a gesture already in progress. A reload
 * mid-drag swaps out the card in hand -- the drag the browser owns no longer
 * matches the list the drop is measured against. A column reordered while a
 * card menu is open slides the buttons under the pointer, which turns the next
 * click into a move nobody asked for. A write already reloads when it lands.
 * A hidden tab is nobody looking, and `visibilitychange` catches it up. */
const busyWithSomething = () =>
  !!dragging.value || working.value || menuFor.value !== null || document.hidden

const refresh = async () => {
  if (busyWithSomething()) return scheduleRefresh(RETRY_SOON)
  await load({ quiet: true })
  scheduleRefresh()
}

const scheduleRefresh = (delay = REFRESH_EVERY) => {
  if (refreshTimer) clearTimeout(refreshTimer)
  refreshTimer = setTimeout(refresh, delay)
}

/* Coming back to the tab is both the moment the board is most out of date and
 * the moment someone is about to act on it, so it does not sit out the rest of
 * the minute first. Going away reschedules too, which is harmless. */
const onVisibility = () => {
  if (!document.hidden) refresh()
}

onMounted(async () => {
  await load()
  await nextTick()
  measure()
  scheduleRefresh()
})
document.addEventListener('visibilitychange', onVisibility)
watch([kind, product], () => (menuFor.value = null))

/* A different game is a different set of cards, so the board is re-read rather
 * than filtered: `closedOnBoard` is a per-board limit on the server, and the
 * two boards' archives are not interchangeable. Loading again, because the
 * board on screen belongs to the game being left. */
watch(product, async () => {
  loading.value = true
  board.value = null
  await load()
})

const ofKind = (which: Api.ReportKind) =>
  (board.value?.reports ?? []).filter((report) => report.kind === which)

const counts = computed(() => ({
  bug: ofKind('bug').length,
  feature: ofKind('feature').length,
}))

const statuses = computed(() =>
  showClosed.value ? (board.value?.statuses ?? []) : (board.value?.openStatuses ?? []),
)

// --- the board is wider than the window ------------------------------------

/* Six columns do not fit in a narrow window, and macOS hides a scrollbar until
 * something moves it: without an edge that says so, a board whose first column
 * fills the screen reads as a list with no columns at all. */
const columnsEl = ref<HTMLElement | null>(null)
const canLeft = ref(false)
const canRight = ref(false)

const measure = () => {
  const el = columnsEl.value
  canLeft.value = !!el && el.scrollLeft > 4
  canRight.value = !!el && el.scrollLeft + el.clientWidth < el.scrollWidth - 4
}

const nudge = (direction: 1 | -1) => {
  const el = columnsEl.value
  if (!el) return
  const step = el.querySelector<HTMLElement>('.column')?.offsetWidth ?? 260
  el.scrollBy({ left: direction * (step + 10), behavior: 'smooth' })
}

/* A card cannot be dropped on a column that is off the edge, so holding one
 * over the edge pulls the board along. */
const dragNear = (event: DragEvent) => {
  const el = columnsEl.value
  if (!dragging.value || !el) return
  const box = el.getBoundingClientRect()
  if (event.clientX < box.left + 70) el.scrollBy({ left: -18 })
  else if (event.clientX > box.right - 70) el.scrollBy({ left: 18 })
}

watch([statuses, kind, product, sort], async () => {
  await nextTick()
  measure()
})

/* The window is not the only thing that resizes this. The board is mounted
 * inside a page that is still arriving -- the section fades in, and until it
 * has the row of columns is laid out against a box that is not yet its own --
 * so a measurement taken once on mount can describe a board that no longer
 * exists. Watching the element itself catches every one of those, and the
 * `resize` listener stays for the window changing under a settled board. */
let watchingSize: ResizeObserver | null = null
watch(columnsEl, (el) => {
  watchingSize?.disconnect()
  watchingSize = null
  if (!el || typeof ResizeObserver === 'undefined') return
  watchingSize = new ResizeObserver(() => measure())
  watchingSize.observe(el)
})

window.addEventListener('resize', measure)
onBeforeUnmount(() => {
  watchingSize?.disconnect()
  window.removeEventListener('resize', measure)
  window.removeEventListener('keydown', onKeydown)
  document.removeEventListener('visibilitychange', onVisibility)
  if (refreshTimer) clearTimeout(refreshTimer)
  endDrag()
})

/* The cards of one column of the board being shown, the one in hand included:
 * it is hidden while dragged, not taken out of the page. A drag whose source
 * node leaves the document is a drag Chrome throws away. */
const column = (status: string) =>
  inSortOrder(ofKind(kind.value).filter((report) => report.status === status))

// --- dragging -------------------------------------------------------------

const dragging = ref<Api.Report | null>(null)

/* Where the card would land, named by the card it would land above -- `before:
 * null` is the end of the column. An index would be counted against a list
 * that still holds the hidden card in hand, and so would be off by one from
 * the side the card came from. */
const dropAt = ref<{ status: string; before: string | null } | null>(null)

type Slot = { gap: true } | { gap: false; report: Api.Report }

/* What a column draws: its cards, with a gap opened where the card in hand
 * would land. */
const slots = (status: string): Slot[] => {
  const cards: Slot[] = []
  const at = dragging.value ? dropAt.value : null
  for (const report of column(status)) {
    if (at?.status === status && at.before === report.id) cards.push({ gap: true })
    cards.push({ gap: false, report })
  }
  if (at?.status === status && at.before === null) cards.push({ gap: true })
  return cards
}

const startDrag = (event: DragEvent, report: Api.Report) => {
  menuFor.value = null
  if (event.dataTransfer) {
    event.dataTransfer.effectAllowed = 'move'
    // Firefox will not start a drag without data on the transfer.
    event.dataTransfer.setData('text/plain', report.id)
  }
  /* Only once the browser owns the drag. Hiding the card while `dragstart` is
   * still running cancels the drag, which is what a card that shivers under
   * the pointer and stays where it was looks like. */
  takingHold = setTimeout(() => {
    takingHold = null
    dragging.value = report
  }, 0)
}

/* A drag that is over before that timer runs would otherwise leave the card
   hidden with nothing holding it. */
let takingHold: ReturnType<typeof setTimeout> | null = null

const endDrag = () => {
  if (takingHold) clearTimeout(takingHold)
  takingHold = null
  dragging.value = null
  dropAt.value = null
}

/* Which card the pointer is above, measured against each card's middle. The
 * card in hand is hidden but still in the list, and is not one of the answers. */
const overColumn = (event: DragEvent, status: string) => {
  if (!dragging.value) return
  event.preventDefault()
  const list = event.currentTarget as HTMLElement
  const cards = [...list.querySelectorAll<HTMLElement>('[data-card]')].filter(
    (el) => el.dataset.card !== dragging.value?.id,
  )
  let before: string | null = null
  for (const el of cards) {
    const box = el.getBoundingClientRect()
    if (event.clientY < box.top + box.height / 2) {
      before = el.dataset.card ?? null
      break
    }
  }
  dropAt.value = { status, before }
}

/* Leaving one of the column's own cards is not leaving the column: `dragleave`
 * fires on the list every time the pointer crosses into a card inside it, and
 * dropping the gap on each of them is the flicker. */
const leaveColumn = (event: DragEvent, status: string) => {
  const list = event.currentTarget as HTMLElement
  const to = event.relatedTarget as Node | null
  if (to && list.contains(to)) return
  if (dropAt.value?.status === status) dropAt.value = null
}

const drop = async (status: string) => {
  const report = dragging.value
  const target = dropAt.value
  if (!report || !target) {
    endDrag()
    return
  }

  /* A card dragged out of a selection takes the selection with it. Clicking a
   * card is how you pick it now, so the card under the pointer is very often
   * one of several, and a drag that moved only that one would leave the others
   * behind without saying so. */
  const group = selected.value.has(report.id) ? selectedReports.value : [report]
  const groupIds = group.map((other) => other.id)
  const inGroup = new Set(groupIds)

  /* Measured against the column as it is being read, whatever put it in that
   * order. */
  const ids = column(status)
    .filter((other) => !inGroup.has(other.id))
    .map((other) => other.id)
  const at = target.before ? ids.indexOf(target.before) : -1
  ids.splice(at < 0 ? ids.length : at, 0, ...groupIds)
  endDrag()

  /* A drop is an order, and there is nowhere to put one but the board's own.
   * The sort it was read in is the order being sent, so nothing jumps: this
   * hands that order to the board and leaves the card where it was let go. */
  sort.value = 'manual'

  /* Moved on screen before the server hears about it: a card that springs back
   * to where it was for half a second reads as a drop that failed. */
  if (board.value) {
    /* The mark goes with the move, here as well as on the server: the card is
     * already in its new column on screen, and a colour that lingers until the
     * reload says the board is still waiting on a question it has moved past. */
    const moved = new Map(
      group.map((other) => [
        other.id,
        { ...other, status: status as Api.ReportStatus, awaitingResponse: null },
      ]),
    )
    /* The destination column, laid out in exactly the order just sent, and
     * every other card left in the order it was already in. Position is what
     * the server is being told; until it answers, this list is what says so. */
    const landed = new Set(ids)
    const held = board.value.reports
    const landedCards = ids
      .map((id) => moved.get(id) ?? held.find((other) => other.id === id))
      .filter((other): other is Api.Report => !!other)
    const rest = held.filter((other) => !landed.has(other.id))
    board.value = { ...board.value, reports: [...rest, ...landedCards] }
  }

  /* The cards are where they were being put, so the selection has done its
   * job; leaving it on invites the next bulk action to hit it by accident. */
  clearSelection()

  working.value = true
  try {
    await Api.orderReports(status as Api.ReportStatus, ids)
  } finally {
    working.value = false
    await load()
  }
}

// --- the card menu, which is how any of this works on a phone --------------

const move = async (report: Api.Report, status: Api.ReportStatus) => {
  menuFor.value = null
  if (report.status === status) return
  working.value = true
  try {
    await Api.updateReport(report.id, { status })
    await load()
  } finally {
    working.value = false
  }
}

/* A deploy finishes a whole column at once: what went out went out together,
 * and clearing Deploying card by card is the same fact confirmed six times.
 *
 * One call, because the reorder endpoint already moves every id it is given
 * into the status it is given -- so each card writes its status event and the
 * reporters all hear about it, exactly as if each had been dragged across.
 * Only the board on screen: bugs and requests deploy together, but the other
 * board's cards are not in front of you to be counted.
 */
const markAllDeployed = async () => {
  const ids = column(DEPLOYING).map((report) => report.id)
  if (ids.length === 0) return
  if (!window.confirm(t('reports.board.confirmDeployed', ids.length))) return
  working.value = true
  try {
    await Api.orderReports('done', ids)
    await load()
  } finally {
    working.value = false
  }
}

/* Say the board is waiting to hear back, or take the mark off again.
 *
 * Sent on its own, because the server clears the mark on anything else in the
 * same call -- a card that has just been moved or replied to is a card whose
 * question has been overtaken. That is also why there is nothing here for
 * "answered": a reply after the mark is what turns the card green, and the
 * board is told so by the next load rather than by a second thing to click. */
const toggleAwaiting = async (report: Api.Report) => {
  menuFor.value = null
  working.value = true
  try {
    await Api.updateReport(report.id, { awaitingResponse: !report.awaitingResponse })
    await load()
  } finally {
    working.value = false
  }
}

// --- selecting cards without opening them ---------------------------------

/* The board's answer to a GitHub issue list: tick cards where they sit and act
 * on the lot of them, rather than opening six reports to move six reports.
 *
 * Ids rather than reports, because the board reloads after every write and the
 * objects are replaced each time; an id still means the same card.
 */
const selected = ref<Set<string>>(new Set())

const anySelected = computed(() => selected.value.size > 0)
const selectedReports = computed(() =>
  ofKind(kind.value).filter((report) => selected.value.has(report.id)),
)

/* Every selected card is already marked, so the one button reads as "take it
 * off" rather than leaving the pair of them ambiguous on a mixed selection. */
const allSelectedAwaiting = computed(
  () => anySelected.value && selectedReports.value.every((report) => report.awaitingResponse),
)

/* Where a shift-click measures from: the last card ticked by hand. Null once
 * the selection is cleared, so the next shift-click is an ordinary one. */
let anchor: { status: string; id: string } | null = null

const setSelected = (ids: string[], on: boolean) => {
  const next = new Set(selected.value)
  for (const id of ids) (on ? next.add(id) : next.delete(id))
  selected.value = next
}

/* Shift extends from the last card ticked, within its own column: a range
 * across two columns would have to invent an order the board does not have. */
const toggleSelect = (report: Api.Report, event: MouseEvent) => {
  const on = !selected.value.has(report.id)
  if (event.shiftKey && anchor && anchor.status === report.status) {
    const ids = column(report.status).map((other) => other.id)
    const from = ids.indexOf(anchor.id)
    const to = ids.indexOf(report.id)
    if (from >= 0 && to >= 0) {
      setSelected(ids.slice(Math.min(from, to), Math.max(from, to) + 1), on)
      anchor = { status: report.status, id: report.id }
      return
    }
  }
  setSelected([report.id], on)
  anchor = on ? { status: report.status, id: report.id } : null
}

/* A click anywhere on the card picks it. Anything inside it that does
 * something of its own -- the title's link, the menu, the buttons in it -- is
 * let through instead, or selecting a card and opening one would be the same
 * gesture. */
const pickCard = (report: Api.Report, event: MouseEvent) => {
  const target = event.target as HTMLElement | null
  if (target?.closest('a, button, input, select, textarea')) return
  toggleSelect(report, event)
}

/* Shift-clicking text selects the text, so a range picked by shift-click would
 * come with half the column highlighted. Only `mousedown` is early enough to
 * stop a selection that has not started yet. */
const holdWithoutSelecting = (event: MouseEvent) => {
  if (event.shiftKey) event.preventDefault()
}

const columnAllSelected = (status: string) => {
  const cards = column(status)
  return cards.length > 0 && cards.every((report) => selected.value.has(report.id))
}

const toggleColumn = (status: string) => {
  const ids = column(status).map((report) => report.id)
  setSelected(ids, !columnAllSelected(status))
  anchor = null
}

const clearSelection = () => {
  selected.value = new Set()
  anchor = null
}

/* Ids outlive the cards they name. A card deleted or re-kinded somewhere else
 * between two polls would otherwise stay in the count for ever, while every
 * action skipped it -- the bar would read "3 selected" over two cards. */
const pruneSelection = () => {
  if (selected.value.size === 0) return
  const live = new Set((board.value?.reports ?? []).map((report) => report.id))
  const next = new Set([...selected.value].filter((id) => live.has(id)))
  if (next.size !== selected.value.size) selected.value = next
}

/* The other board's cards are not in front of you, and a selection you cannot
 * see is a selection you will act on by accident. */
watch([kind, product], clearSelection)

const onKeydown = (event: KeyboardEvent) => {
  if (event.key === 'Escape' && anySelected.value) clearSelection()
}
window.addEventListener('keydown', onKeydown)

/* Run one call per card and reload once, rather than a reload apiece: the
 * board is one fetch, and six of them in a row is six redraws. */
const inBulk = async (run: () => Promise<unknown>) => {
  working.value = true
  try {
    await run()
    clearSelection()
    await load()
  } finally {
    working.value = false
  }
}

/* The destination column in the order it will end up in: what is already there
 * first, then the cards joining it. The endpoint writes positions 1..n for
 * exactly the ids it is given, so sending only the newcomers would number them
 * over the top of the cards already in the column. */
const moveSelected = (status: Api.ReportStatus) => {
  const ids = column(status).map((report) => report.id)
  const joining = selectedReports.value
    .filter((report) => report.status !== status)
    .map((report) => report.id)
  if (joining.length === 0) return
  return inBulk(() => Api.orderReports(status, [...ids, ...joining]))
}

const markSelectedAwaiting = () => {
  const on = !allSelectedAwaiting.value
  const targets = selectedReports.value.filter((report) => !!report.awaitingResponse !== on)
  if (targets.length === 0) return
  return inBulk(() =>
    Promise.all(targets.map((report) => Api.updateReport(report.id, { awaitingResponse: on }))),
  )
}

const removeSelected = () => {
  const targets = selectedReports.value
  if (targets.length === 0) return
  if (!window.confirm(t('reports.board.selection.confirmDelete', targets.length))) return
  return inBulk(() => Promise.all(targets.map((report) => Api.deleteReport(report.id))))
}

const remove = async (report: Api.Report) => {
  menuFor.value = null
  if (!window.confirm(t('reports.admin.confirmDelete', { number: report.number }))) return
  working.value = true
  try {
    await Api.deleteReport(report.id)
    await load()
  } finally {
    working.value = false
  }
}
</script>

<template>
  <div class="board-page">
    <header class="masthead">
      <!-- Which game, then which kind within it. Two levels because they are
           two different questions: the game decides which cards exist, the
           tab decides which of them is on screen. -->
      <nav class="products" :aria-label="$t('reports.board.products.label')">
        <RouterLink
          v-for="which in PRODUCTS"
          :key="which"
          class="product"
          :class="{ on: product === which }"
          :to="{ name: routeFor(which), params: { kind } }"
        >
          <font-awesome-icon :icon="which === '3ed' ? 'dice-d20' : 'layer-group'" />
          {{ $t(`reports.board.products.${which}`) }}
        </RouterLink>
      </nav>

      <nav class="boards">
        <RouterLink
          v-for="tab in (['bug', 'feature'] as Api.ReportKind[])"
          :key="tab"
          class="tab"
          :class="{ on: kind === tab }"
          :to="{ name: boardRoute, params: { kind: tab } }"
        >
          <font-awesome-icon :icon="tab === 'feature' ? 'lightbulb' : 'bug'" />
          {{ $t(`reports.board.${tab}s`) }}
          <span class="tally">{{ counts[tab] }}</span>
        </RouterLink>
      </nav>

      <!-- Beside the finished-columns toggle: the two are the same kind of
           thing, a way of reading the board rather than a change to it. -->
      <label class="toggle sort">
        <span>{{ $t('reports.board.sort.label') }}</span>
        <select v-model="sort">
          <option v-for="option in SORTS" :key="option" :value="option">
            {{ $t(`reports.board.sort.${option}`) }}
          </option>
        </select>
      </label>

      <label class="toggle">
        <input v-model="showClosed" type="checkbox" />
        {{ $t('reports.board.showClosed') }}
      </label>
    </header>

    <!-- Only while something is ticked: an empty bar is a row of buttons that
         do nothing, and it would hold a strip of the board open all day. -->
    <div v-if="anySelected" class="selection-bar">
      <span class="tally">{{ $t('reports.board.selection.count', selected.size) }}</span>
      <!-- Beside the count rather than at the far end: the row is nine status
           tags wide before it reaches the actions, and a word at the end of
           that is a word on a line of its own. -->
      <button
        class="unpick"
        :disabled="working"
        :aria-label="$t('reports.board.selection.clear')"
        :title="$t('reports.board.selection.clear')"
        @click="clearSelection"
      >
        <font-awesome-icon icon="times" />
      </button>
      <span class="move-label">{{ $t('reports.board.moveTo') }}</span>
      <button
        v-for="other in board?.statuses ?? []"
        :key="other"
        class="move"
        :disabled="working"
        @click="moveSelected(other as Api.ReportStatus)"
      >
        <ReportStatusTag :status="other as Api.ReportStatus" small />
      </button>
      <button class="bar-action" :disabled="working" @click="markSelectedAwaiting">
        <font-awesome-icon icon="hourglass-half" />
        {{
          allSelectedAwaiting
            ? $t('reports.board.awaiting.clear')
            : $t('reports.board.awaiting.set')
        }}
      </button>
      <button class="bar-action danger" :disabled="working" @click="removeSelected">
        <font-awesome-icon icon="trash" />
        {{ $t('reports.board.selection.delete') }}
      </button>
    </div>

    <p v-if="failed" class="note">{{ $t('reports.loadFailed') }}</p>
    <p v-else-if="loading" class="note">{{ $t('reports.loading') }}</p>

    <div v-if="board" class="tray" :class="{ 'more-left': canLeft, 'more-right': canRight }">
      <button v-if="canLeft" class="edge left" :aria-label="$t('reports.board.scrollLeft')" @click="nudge(-1)">
        <font-awesome-icon icon="chevron-left" />
      </button>
      <button v-if="canRight" class="edge right" :aria-label="$t('reports.board.scrollRight')" @click="nudge(1)">
        <font-awesome-icon icon="chevron-right" />
      </button>

      <div ref="columnsEl" class="columns" :class="{ working }" @scroll="measure" @dragover="dragNear">
        <section
          v-for="status in statuses"
          :key="status"
          class="column"
          :class="{ over: dropAt?.status === status }"
        >
          <header>
            <!-- Hidden from the page until there is something to tick, so an
                 empty column's header is not a checkbox beside nothing. -->
            <input
              v-if="column(status).length > 0"
              class="pick all"
              type="checkbox"
              :checked="columnAllSelected(status)"
              :aria-label="$t('reports.board.selection.column')"
              :title="$t('reports.board.selection.column')"
              @change="toggleColumn(status)"
            />
            <ReportStatusTag :status="status as Api.ReportStatus" />
            <span class="count">{{ column(status).length }}</span>
            <button
              v-if="status === DEPLOYING && column(status).length > 0"
              class="deployed"
              :disabled="working"
              :title="$t('reports.board.markDeployedLong')"
              @click="markAllDeployed"
            >
              <font-awesome-icon icon="check-double" />
              {{ $t('reports.board.markDeployed') }}
            </button>
          </header>
  
          <ul
            class="cards"
            @dragover="overColumn($event, status)"
            @dragleave="leaveColumn($event, status)"
            @drop.prevent="drop(status)"
          >
            <li
              v-for="slot in slots(status)"
              :key="slot.gap ? 'gap' : slot.report.id"
              :class="{ inhand: !slot.gap && slot.report.id === dragging?.id }"
            >
              <div v-if="slot.gap" class="placeholder"></div>
              <article
                v-else
                :data-card="slot.report.id"
                class="card"
                :class="[
                  slot.report.awaitingResponse ? `is-${slot.report.awaitingResponse}` : null,
                  { picked: selected.has(slot.report.id) },
                ]"
                draggable="true"
                @dragstart="startDrag($event, slot.report)"
                @dragend="endDrag"
                @mousedown="holdWithoutSelecting"
                @click="pickCard(slot.report, $event)"
              >
                <!-- The card is the control. Its title is still a link to the
                     report and the card is still a handle to drag it by, so
                     `pickCard` lets anything with a job of its own through. -->
                <RouterLink
                  class="face"
                  :to="{ name: 'Report', params: { number: slot.report.number }, query: { board: kind } }"
                >
                  <span class="number">#{{ slot.report.number }}</span>
                  <span class="title" :title="slot.report.title">{{ slot.report.title }}</span>
                </RouterLink>
  
                <div class="card-meta">
                  <span v-if="slot.report.author" class="who">{{ slot.report.author }}</span>
                  <span v-if="slot.report.blocking" class="blocking" :title="$t('reports.blockingLong')">
                    <font-awesome-icon icon="ban" />
                  </span>
                  <span
                    v-if="slot.report.awaitingResponse"
                    class="awaiting"
                    :title="$t(`reports.board.awaiting.${slot.report.awaitingResponse}`)"
                  >
                    <font-awesome-icon
                      :icon="slot.report.awaitingResponse === 'answered' ? 'comment' : 'hourglass-half'"
                    />
                  </span>
                  <span v-if="slot.report.game" class="has-game" :title="$t('reports.game.title')">
                    <font-awesome-icon icon="dice-d20" />
                  </span>
                  <span v-if="slot.report.comments > 0" class="replies">
                    <font-awesome-icon icon="comment" /> {{ slot.report.comments }}
                  </span>
                  <OnClickOutside class="menu-wrap" @trigger="menuFor = menuFor === slot.report.id ? null : menuFor">
                    <button
                      class="more"
                      :aria-label="$t('reports.board.cardMenu')"
                      :disabled="working"
                      @click.stop="menuFor = menuFor === slot.report.id ? null : slot.report.id"
                    >
                      <font-awesome-icon icon="ellipsis" />
                    </button>
                    <div v-if="menuFor === slot.report.id" class="menu">
                      <p>{{ $t('reports.board.moveTo') }}</p>
                      <button
                        v-for="other in board.statuses"
                        :key="other"
                        :disabled="other === slot.report.status"
                        @click="move(slot.report, other as Api.ReportStatus)"
                      >
                        <ReportStatusTag :status="other as Api.ReportStatus" small />
                      </button>
                      <button @click="toggleAwaiting(slot.report)">
                        <font-awesome-icon icon="hourglass-half" />
                        {{
                          slot.report.awaitingResponse
                            ? $t('reports.board.awaiting.clear')
                            : $t('reports.board.awaiting.set')
                        }}
                      </button>
                      <button class="danger" @click="remove(slot.report)">
                        <font-awesome-icon icon="trash" /> {{ $t('reports.admin.delete') }}
                      </button>
                    </div>
                  </OnClickOutside>
                </div>
              </article>
            </li>
  
            <li v-if="column(status).length === 0 && dropAt?.status !== status" class="column-empty">
              {{ $t('reports.board.emptyColumn') }}
            </li>
          </ul>
        </section>
      </div>
    </div>
  </div>
</template>

<style scoped>
/* Quieter than the bug/feature tabs below it: which game you are looking at
   changes rarely, and it should not read as loud as the tab you change all
   day. */
.products {
  display: flex;
  gap: 4px;
  margin-right: 10px;
}

.product {
  align-items: center;
  border-radius: 3px;
  color: #8e94a3;
  display: flex;
  font-size: 0.78rem;
  gap: 6px;
  padding: 5px 10px;
  text-decoration: none;
  text-transform: uppercase;
  transition: color 0.15s, background 0.15s;
}

.product:hover {
  background: rgba(255, 255, 255, 0.06);
  color: #c4b5fd;
}

.product.on {
  background: rgba(255, 255, 255, 0.08);
  color: #e8e8e8;
}

/* The page is the board: it fills the admin shell's content area exactly, and
   nothing outside a column scrolls. Three nested scrollers -- the page, the row
   of columns and the column -- is what made the wheel land on whichever one
   happened to be under the pointer. */
.board-page {
  display: flex;
  flex: 1;
  flex-direction: column;
  gap: 10px;
  min-height: 0;
}

.masthead {
  align-items: center;
  display: flex;
  flex: none;
  flex-wrap: wrap;
  gap: 10px 16px;
}

.boards {
  display: flex;
  gap: 4px;
  margin-right: auto;
}

.tab {
  align-items: center;
  background: var(--box-background);
  border: 1px solid var(--box-border);
  border-radius: 5px;
  color: var(--title);
  display: flex;
  gap: 7px;
  padding: 7px 12px;
  text-decoration: none;
}

.tab.on {
  background: var(--button-1-muted);
  border-color: var(--button-1);
  color: var(--text);
}

.tally {
  background: var(--background-dark);
  border-radius: 999px;
  font-size: 0.75em;
  font-variant-numeric: tabular-nums;
  min-width: 1.7em;
  padding: 2px 5px;
  text-align: center;
}

.toggle {
  align-items: center;
  color: var(--title);
  cursor: pointer;
  display: flex;
  font-size: 0.9em;
  gap: 6px;
}

.sort select {
  background: var(--box-background);
  border: 1px solid var(--box-border);
  border-radius: 4px;
  color: var(--text);
  cursor: pointer;
  font-family: inherit;
  font-size: inherit;
  padding: 5px 7px;
}

.sort select:hover {
  border-color: var(--button-1);
}

.note {
  color: var(--title);
  flex: none;
  margin: 0;
}

/* Holds the one thing that scrolls sideways, and the edges that say so.
   A container, not a media query: what decides how wide a column should be is
   the room the board has, and the admin rail takes a third of the window. */
.tray {
  container-type: inline-size;
  display: flex;
  flex: 1;
  min-height: 0;
  position: relative;
}

/* A fade at whichever end has more board behind it. It must not take the
   pointer: it lies over the cards of the column under it. */
.tray::before,
.tray::after {
  bottom: 12px;
  content: '';
  opacity: 0;
  pointer-events: none;
  position: absolute;
  top: 0;
  transition: opacity 0.15s;
  width: 40px;
  z-index: 2;
}

.tray::before {
  background: linear-gradient(to right, var(--background), transparent);
  left: 0;
}

.tray::after {
  background: linear-gradient(to left, var(--background), transparent);
  right: 0;
}

.tray.more-left::before,
.tray.more-right::after {
  opacity: 1;
}

/* A mouse has no sideways wheel, so the fade is also a button. */
.edge {
  align-items: center;
  background: var(--background-dark);
  border: 1px solid var(--box-border);
  border-radius: 50%;
  color: var(--text);
  cursor: pointer;
  display: flex;
  height: 30px;
  justify-content: center;
  padding: 0;
  position: absolute;
  top: 50%;
  translate: 0 -50%;
  width: 30px;
  z-index: 3;
}

.edge:hover {
  border-color: var(--button-1);
}

.edge.left {
  left: 2px;
}

.edge.right {
  right: 2px;
}

.columns {
  display: flex;
  flex: 1;
  gap: 10px;
  min-height: 0;
  overflow-x: auto;
  overflow-y: hidden;
  padding-bottom: 6px;
  scrollbar-color: var(--background-mid) transparent;
  scrollbar-width: thin;
}

/* Left to itself macOS hides this until the board is already moving, which is
   exactly when nobody needs telling. */
.columns::-webkit-scrollbar {
  height: 9px;
}

.columns::-webkit-scrollbar-thumb {
  background: var(--background-mid);
  border-radius: 999px;
}

.columns::-webkit-scrollbar-track {
  background: transparent;
}

.columns.working {
  opacity: 0.65;
}

.column {
  background: var(--background-dark);
  border: 1px solid var(--box-border);
  border-radius: 6px;
  display: flex;
  flex: 0 0 290px;
  flex-direction: column;
  min-height: 0;
  padding: 10px;
}

.column.over {
  border-color: var(--button-1);
}

.column > header {
  align-items: center;
  display: flex;
  flex: none;
  gap: 8px;
  padding-bottom: 8px;
}

.count {
  color: var(--title);
  font-size: 0.8em;
  font-variant-numeric: tabular-nums;
  margin-left: auto;
}

/* Quiet until wanted: a column header is a label and a tally, and a third thing
   shouting in it would be read before either. */
.deployed {
  background: none;
  border: 1px solid var(--box-border);
  border-radius: 4px;
  color: var(--title);
  cursor: pointer;
  flex: none;
  font-size: 0.75em;
  padding: 3px 6px;
}

.deployed:hover:not(:disabled) {
  border-color: var(--button-1);
  color: var(--text);
}

/* The only vertical scroller on the page. */
.cards {
  display: flex;
  flex: 1;
  flex-direction: column;
  gap: 8px;
  list-style: none;
  margin: 0;
  min-height: 0;
  overflow-y: auto;
  padding: 0;
  scrollbar-width: thin;
}

/* The card in hand keeps its place in the page so the drag survives, but not
   its place in the column: the gap stands in for it. */
.cards li.inhand {
  display: none;
}

.placeholder {
  background: color-mix(in srgb, var(--button-1) 18%, transparent);
  border: 1px dashed var(--button-1);
  border-radius: 5px;
  height: 56px;
}

.card {
  background: var(--box-background);
  border: 1px solid var(--box-border);
  border-radius: 5px;
  cursor: grab;
  display: grid;
  gap: 6px;
  padding: 9px 10px;
}

.card:active {
  cursor: grabbing;
}

/* The column header's "all" box. The cards have no box of their own -- a click
   on the card is what picks it -- so this is the only one left. */
.pick {
  accent-color: var(--button-1);
  cursor: pointer;
  flex: none;
  margin: 2px 0 0;
}

/* The card's own border, lit up. A border rather than a fill because the card
   already carries a colour of its own for the waiting states and a selection
   has to be legible on top of either; the hairline outline doubles its weight
   without the 1px of layout shift a thicker border would cost. */
.card.picked {
  border-color: var(--button-1);
  outline: 1px solid var(--button-1);
}

/* The bar that appears once anything is ticked.

   Above the columns rather than floating over them: it is the one place on
   this page that is not a column, and a bar that covers cards would cover the
   cards you are choosing. It wraps rather than scrolls -- every status is a
   destination, and a destination you have to scroll to find is one you will
   not use. */
.selection-bar {
  align-items: center;
  background: var(--box-background);
  border: 1px solid var(--button-1);
  border-radius: 6px;
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  padding: 8px 10px;
}

.selection-bar .tally {
  color: var(--title);
  font-weight: 700;
}

.selection-bar .move-label {
  color: var(--title);
  font-size: 0.8em;
  opacity: 0.7;
  text-transform: uppercase;
}

.selection-bar .move {
  background: transparent;
  border: 0;
  cursor: pointer;
  padding: 0;
}

.selection-bar .move:disabled {
  cursor: not-allowed;
  opacity: 0.5;
}

.bar-action {
  align-items: center;
  background: transparent;
  border: 1px solid var(--box-border);
  border-radius: 3px;
  color: var(--title);
  cursor: pointer;
  display: inline-flex;
  font-size: 0.8em;
  gap: 6px;
  padding: 5px 9px;
}

.bar-action:hover:not(:disabled) {
  background: rgba(255, 255, 255, 0.06);
}

.bar-action:disabled {
  cursor: not-allowed;
  opacity: 0.5;
}

.bar-action.danger {
  color: var(--delete);
}

/* Reads as part of the count it sits against, which is why it is a glyph and
   not another button in the row of them. */
.unpick {
  background: transparent;
  border: 0;
  border-radius: 3px;
  color: var(--title);
  cursor: pointer;
  line-height: 1;
  margin-right: 4px;
  opacity: 0.6;
  padding: 4px 6px;
}

.unpick:hover:not(:disabled) {
  background: rgba(255, 255, 255, 0.08);
  opacity: 1;
}

.unpick:disabled {
  cursor: not-allowed;
  opacity: 0.3;
}

/* Waiting on them, and answered by them.
 *
 * A tinted face and a stripe down the leading edge rather than a tag: the
 * point of the colour is to be read from across a column without stopping on
 * any one card, which is also why the stripe is on the side a left-to-right
 * eye reaches first. The icon in the meta row carries the same fact for anyone
 * the colour does not reach.
 *
 * Deliberately not the board's own accent: these two say something about a
 * conversation, not about which column a card is in. */
.card.is-waiting {
  background: color-mix(in srgb, #d4a50a 14%, var(--box-background));
  border-color: color-mix(in srgb, #d4a50a 55%, var(--box-border));
  box-shadow: inset 3px 0 0 #d4a50a;
}

.card.is-answered {
  background: color-mix(in srgb, var(--spooky-green) 16%, var(--box-background));
  border-color: color-mix(in srgb, var(--spooky-green) 60%, var(--box-border));
  box-shadow: inset 3px 0 0 var(--spooky-green);
}

.card.is-waiting .awaiting {
  color: #d4a50a;
}

.card.is-answered .awaiting {
  color: var(--spooky-green);
}

.card:hover {
  border-color: var(--background-mid);
}

.face {
  color: var(--text);
  display: grid;
  gap: 3px;
  min-width: 0;
  text-decoration: none;
}

.number {
  color: var(--title);
  font-size: 0.75em;
  font-variant-numeric: tabular-nums;
}

/* Three lines and then an ellipsis. A column of cards is read by scanning it,
   and one report with a paragraph for a title pushed the rest of them off the
   screen; the whole title is still a hover and a click away. */
.title {
  -webkit-box-orient: vertical;
  -webkit-line-clamp: 3;
  display: -webkit-box;
  font-size: 0.92em;
  line-clamp: 3;
  line-height: 1.35;
  overflow: hidden;
  overflow-wrap: anywhere;
}

.face:hover .title {
  text-decoration: underline;
}

.card-meta {
  align-items: center;
  color: var(--title);
  display: flex;
  font-size: 0.75em;
  gap: 8px;
}

.who {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.blocking {
  color: var(--survivor);
}

.has-game {
  opacity: 0.7;
}

.replies {
  flex: none;
}

.menu-wrap {
  margin-left: auto;
  position: relative;
}

.more {
  background: none;
  border: none;
  color: var(--title);
  cursor: pointer;
  line-height: 1;
  opacity: 0.6;
  padding: 2px 4px;
}

.more:hover {
  opacity: 1;
}

.menu {
  background: var(--background-dark);
  border: 1px solid var(--box-border);
  border-radius: 5px;
  box-shadow: 0 6px 18px rgba(0, 0, 0, 0.45);
  display: grid;
  gap: 2px;
  padding: 6px;
  position: absolute;
  right: 0;
  top: 100%;
  width: max-content;
  z-index: 2;
}

.menu p {
  color: var(--title);
  font-size: 0.9em;
  margin: 0 0 2px;
  opacity: 0.7;
}

.menu button {
  background: none;
  border: none;
  border-radius: 3px;
  color: var(--text);
  cursor: pointer;
  display: flex;
  gap: 6px;
  padding: 4px 6px;
  text-align: left;
}

.menu button:hover:not(:disabled) {
  background: var(--box-background);
}

.menu button:disabled {
  cursor: default;
  opacity: 0.4;
}

.menu .danger {
  border-top: 1px solid var(--box-border);
  color: var(--survivor);
  margin-top: 4px;
  padding-top: 6px;
}

.column-empty {
  color: var(--title);
  font-size: 0.8em;
  opacity: 0.55;
}

/* Never one column wide: a column that fills the board is a list, and a board
   you cannot see the next column of does not read as a board at all. */
@container (max-width: 1300px) {
  .column {
    flex-basis: 240px;
  }
}

@container (max-width: 600px) {
  .column {
    flex-basis: 210px;
    padding: 8px;
  }

  .card {
    padding: 7px 8px;
  }
}
</style>
