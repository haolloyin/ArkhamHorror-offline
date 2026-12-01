import { getToken } from '@/authToken'
import type {
  Catalog,
  GameMode,
  Report,
  ReportDetail,
  ReportKind,
  ReportsPage,
  TableSummary,
  TableView,
  User,
} from '@/types'

export class ApiError extends Error {
  constructor(
    message: string,
    public status: number,
  ) {
    super(message)
  }
}

async function request<T>(method: string, path: string, body?: unknown): Promise<T> {
  const headers: Record<string, string> = {}
  const token = getToken()
  if (token) headers.Authorization = `Token ${token}`
  if (body !== undefined) headers['Content-Type'] = 'application/json'
  let r: Response
  try {
    r = await fetch(`/api/v1${path}`, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
    })
  } catch {
    throw new ApiError('Could not reach the server', 0)
  }
  const text = await r.text()
  let j: unknown = null
  try {
    j = text ? JSON.parse(text) : null
  } catch {
    j = null
  }
  if (!r.ok) {
    const msg = (j as { error?: string } | null)?.error ?? `${r.status} ${r.statusText}`
    throw new ApiError(msg, r.status)
  }
  return j as T
}

export const errorText = (e: unknown) => (e instanceof Error ? e.message : String(e))

export const whoami = () => request<User>('GET', '/whoami')
export const getCatalog = () => request<Catalog>('GET', '/3ed/catalog')
export const listTables = () => request<{ open: TableSummary[]; mine: TableSummary[] }>('GET', '/3ed/tables')

export interface NewTable {
  name?: string
  seats: number
  expansions: string[]
  mode: GameMode
  scenario?: string
}
export const createTable = (body: NewTable) => request<TableView>('POST', '/3ed/tables', body)
export const getTable = (id: string) => request<TableView>('GET', `/3ed/tables/${id}`)
export const closeTable = (id: string) => request<null>('DELETE', `/3ed/tables/${id}`)
export const joinTable = (id: string, seat?: number) =>
  request<TableView>('POST', `/3ed/tables/${id}/join`, seat === undefined ? {} : { seat })
export const leaveTable = (id: string, seat?: number) =>
  request<TableView>('POST', `/3ed/tables/${id}/leave`, seat === undefined ? {} : { seat })
export const startTable = (id: string) => request<TableView>('POST', `/3ed/tables/${id}/start`, {})
// version: the table being answered; the server refuses an answer to a question that has since changed
export const answer = (id: string, player: number, choice: number, version: number) =>
  request<TableView>('POST', `/3ed/tables/${id}/answer`, { player, choice, version })
export const debug = (id: string, action: { tag: string; contents?: unknown }) =>
  request<TableView>('POST', `/3ed/tables/${id}/debug`, action)
export const undo = (id: string) => request<TableView>('POST', `/3ed/tables/${id}/undo`, {})
// the whole table, engine state included: what a debug file holds and a filed bug uploads
export const exportTable = (id: string) => request<unknown>('GET', `/3ed/tables/${id}/export`)

/* File a report with this table attached, in one call. The server takes the
   export itself and puts the table's name, its version and the export's URL on
   the report's own columns -- so the report is shaped like a card-game one, and
   the export stays admin-only rather than sitting as a link in the body. Only
   a player at the table may; `product: '3ed'` is the server's to decide here. */
export const fileBug = (
  id: string,
  report: { kind: ReportKind; title: string; body: string; blocking?: boolean },
) => request<ReportDetail>('POST', `/3ed/tables/${id}/file-bug`, report)

/* ---------------------------------------------------------- the tracker ---

   One tracker, shared with the card game: the same table, the same numbering
   and the same endpoints. `product: '3ed'` is what puts a report on third
   edition's board instead of the card game's, and what these reads ask for.

   A report about a table is filed through `fileBug` instead, which attaches it.
   This one is for a report about nothing in particular. */

const PRODUCT = '3ed'

export const createReport = (report: {
  kind: ReportKind
  title: string
  body: string
  blocking?: boolean
}) => request<ReportDetail>('POST', '/reports', { ...report, product: PRODUCT })

/* `status` is a single column, or 'open' (the default), 'closed' or 'all'.
   Only third edition's reports: the card game's are a different board and
   nothing here could act on one. */
export const listReports = (params: { status?: string; q?: string; page?: number } = {}) => {
  const query = new URLSearchParams({ product: PRODUCT })
  if (params.status) query.set('status', params.status)
  if (params.q) query.set('q', params.q)
  if (params.page && params.page > 1) query.set('page', String(params.page))
  return request<ReportsPage>('GET', `/reports?${query}`)
}

/* The reports you follow -- filed or replied to -- across both games, so this
   one is filtered here rather than by the server. */
export const myReports = async (): Promise<Report[]> => {
  const all = await request<Report[]>('GET', '/reports/mine')
  return all.filter((r) => r.product === PRODUCT)
}

/* Third edition's reports that look like what is being typed, for the
   "already reported?" panel on the filing form. Ranked on the server by how
   many of the typed words each report uses; closed ones are included, because
   "fixed already" is an answer and it is not on the open list. */
export const similarReports = (q: string) =>
  request<Report[]>('GET', `/reports/similar?${new URLSearchParams({ q, product: PRODUCT })}`)

export const getReport = (number: number) => request<ReportDetail>('GET', `/reports/${number}`)

export const commentOnReport = (number: number, body: string) =>
  request<ReportDetail>('POST', `/reports/${number}/comments`, { body })

/* "I have read this." Clears the unread mark that the list draws, and the one
   the main site's nav badge counts. Fire-and-forget: a mark that fails to save
   is a report that still says it has news, which is the harmless direction. */
export const markReportSeen = (number: number) =>
  request<unknown>('POST', `/reports/${number}/seen`, {}).catch(() => undefined)

/* Ask for a closed report to be looked at again, with the reply saying why.
   Anyone signed in may: "this is still happening" is usually said by somebody
   other than whoever filed it. The reply and the move are one request so the
   conversation reads in the order it happened. */
export const reopenReport = (number: number, body: string) =>
  request<ReportDetail>('POST', `/reports/${number}/reopen`, { body })

export const importTable = (table: unknown) => request<TableView>('POST', '/3ed/tables/import', table)

// same origin as the page, http(s) -> ws(s), and `?token=` auth (the GET upgrades)
export const websocketUrl = (path: string, token: string | null): string => {
  const { protocol, hostname, port } = window.location
  const ws = protocol === 'https:' ? 'wss:' : 'ws:'
  return `${ws}//${hostname}${port ? `:${port}` : ''}/api/v1${path}?token=${encodeURIComponent(token ?? '')}`
}
export const tableSocketUrl = (id: string) => websocketUrl(`/3ed/tables/${id}`, getToken())
