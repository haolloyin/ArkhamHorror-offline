/* eslint-disable @typescript-eslint/no-explicit-any */
// Shapes of the /api/v1/3ed contract. The engine's game JSON is only typed as
// far as the UI reads it; anything aeson-tagged stays loose.

export interface User {
  username: string
  email: string
  beta: boolean
  admin: boolean
}

export type GameMode = 'StandardMode' | 'StoryMode' | 'ChallengeMode'

export interface ScenarioInfo {
  code: string
  name: string
  expansion: string
  playable: boolean
  anomalySet: string | null
}

export interface InvestigatorDef {
  name: string
  occupation: string
  abilityText: string
  health: number
  sanity: number
  focusLimit?: number | null
  skills: Record<string, number>
  roles?: string[]
}

export interface Catalog {
  scenarios: ScenarioInfo[]
  expansions: string[]
  // the boxes the engine has cards for, which is what the lobby may add to a game
  contentExpansions?: string[]
  investigatorNames: Record<string, string>
  investigatorDefs: Record<string, InvestigatorDef>
  cardArt: Record<string, string>
}

export interface Seat {
  player: number
  username: string | null
}

export interface TableOptions {
  expansions: string[]
  mode: GameMode
  // the scenario the table was made for; older tables chose one after starting
  scenario?: string | null
}

export interface TableSummary {
  id: string
  name: string
  hostName: string
  seats: Seat[]
  options: TableOptions
  started: boolean
  createdAt: string
}

export interface GameView {
  game: Game
  cardNames: Record<string, string>
  cardCodes: Record<string, string>
  eventNeighborhoods: Record<string, string>
  unstable: string[]
  massive: number[]
  actionAllowance: Record<string, number>
}

export interface TableView extends Omit<TableSummary, 'createdAt'> {
  version: number
  // what produced this copy: 'answer', 'undo', 'debug', 'join', ...; null when fetched
  cause: string | null
  canUndo: boolean
  view: GameView | null
}

export type TableMessage = { tag: 'TableUpdate'; contents: TableView } | { tag: 'TableClosed' }

export type CardId = number

export interface Tagged {
  tag: string
  contents?: any
}

export interface Choice {
  label: Tagged
  messages?: Tagged[]
}

export interface Question {
  prompt: string
  choices: Choice[]
}

export interface Marker {
  faceUp: boolean
  color: string
}

export interface Space {
  id: string
  name: string
  neighborhood?: string | null
  kind?: Tagged
  doom: number
  clues: number
  markers: Marker[]
}

export interface Neighborhood {
  name: string
  clues: number
  anomaly: boolean
  terror: number
  // terror cards attached to this neighborhood, which lie across its encounter deck
  attachedTerror?: CardId[]
  markers: Marker[]
}

export interface Layout {
  tiles: { neighborhood: string; x: number; y: number }[]
  streets: { space: string; x: number; y: number; angle: number }[]
  anchors: { space: string; x: number; y: number }[]
}

export interface Board {
  spaces: Record<string, Space>
  neighborhoods: Record<string, Neighborhood>
  layout?: Layout | null
  borders?: Record<string, Record<string, unknown>>
}

export interface Investigator {
  id: string
  space: string | null
  money: number
  damage: number
  horror: number
  clues: number
  remnants: number
  focus: [string, number][] | Record<string, number>
  assets: CardId[]
  status: string
  active: boolean
  delayed: boolean
  actionsTaken?: number
}

export interface Monster {
  card: CardId
  space: string | null
  state: { tag: string; contents?: any }
  damage?: number
}

export interface Asset {
  damage?: number
  horror?: number
  flipped?: boolean
  owner?: string | null
}

export interface Die {
  value: number
  removed?: boolean
}

export interface SkillTest {
  investigator: string
  skill: string
  kind?: Tagged
  step: string
  dice: Die[]
  modifier?: number
  bonusDice?: number
  addedSuccesses?: number
  chosenAssets?: CardId[]
}

export interface Encounter {
  card: CardId
  investigator: string
  deck?: Tagged
  section?: [number, number] | null
}

export interface CodexEntry {
  number: number
  card: CardId
  flipped: boolean
  tokens?: { clues?: number; doom?: number } & Record<string, number | undefined>
}

export interface Decks {
  neighborhoods: Record<string, CardId[]>
  street: CardId[]
  anomaly: CardId[]
  ally: CardId[]
  spell: CardId[]
  item: CardId[]
  headline: CardId[]
  headlineDiscard: CardId[]
  monster: CardId[]
  event: CardId[]
  eventDiscard: CardId[]
  display: CardId[]
  // the archive numbers still face down under the codex, in the scenarios that have one,
  // and the codex card they lie under
  investigation?: number[]
  investigationUnder?: number | null
}

export interface Game {
  scenario: string | null
  phase: string
  phasesEntered?: string[]
  round: number
  status: string | Tagged
  mode: string
  expansions: string[]
  debug?: boolean
  players: { id: number; investigator: string | null }[]
  leader?: number | null
  turn?: string | null
  questions: Record<string, Question>
  board: Board
  investigators: Record<string, Investigator>
  monsters: Record<string, Monster>
  assets: Record<string, Asset>
  decks: Decks
  test?: SkillTest | null
  encounter?: Encounter | null
  activeCard?: CardId | null
  revealedEvent?: CardId | null
  activeToken?: string | null
  drawnTokens: string[]
  cup: string[]
  codex: CodexEntry[]
  rumor?: { card: CardId; doom?: number } | null
  log: string[]
  sheetDoom: number
  sheetClues: number
  sheetMarkers: number
  // ally cards lying facedown on the board, each with the space it lies in
  bystanders?: [CardId, string][] | null
}

/* ------------------------------------------------------------- tracker ---

   Bugs and feature requests. The tracker itself lives on the main site and is
   shared with the card game -- one table, one numbering, one communication log
   -- and third edition's reports are the ones filed with `product: '3ed'`.
   They have a board of their own there, and this app reads and writes them
   through the ordinary /api/v1/reports endpoints rather than any 3e-specific
   ones. */

export type ReportKind = 'bug' | 'feature'

export type ReportStatus =
  | 'new'
  | 'todo'
  | 'in-progress'
  | 'ready-for-deploy'
  | 'pending-deploy'
  | 'blocked'
  | 'done'
  | 'declined'
  | 'duplicate'

/* The game a report was filed from. A third-edition report fills the same
   fields from its table: `name` is the table's, `step` its version at filing,
   `currentStep` its version now, and `tableId` stands where the card game's
   `id` would. `tableId` and `exportUrl` are only sent to an admin -- an export
   is the whole game state. */
export interface ReportGame {
  id: string | null
  tableId: string | null
  name: string | null
  step: number | null
  currentStep: number | null
  exportUrl: string | null
}

export interface Report {
  id: string
  number: number
  product: 'lcg' | '3ed'
  kind: ReportKind
  title: string
  status: ReportStatus
  // the account's name, or null where there is none left to show
  author: string | null
  authorAccount: boolean
  blocking: boolean
  hidden: boolean
  duplicateOf: number | null
  comments: number
  // something has happened since you last looked; only ever true on one you follow
  unread: boolean
  following: boolean
  subscribed: boolean
  // the table it was filed from, where it was filed from one
  game: ReportGame | null
  createdAt: string
  updatedAt: string
}

// one entry of the conversation: a reply (`comment`) or a move between columns
export interface ReportLogEntry {
  id: string
  kind: 'comment' | 'status'
  author: string | null
  authorAccount: boolean
  // written by whoever is fixing it, so it can read as an answer rather than a remark
  admin: boolean
  body: string | null
  status: ReportStatus | null
  createdAt: string
}

export interface ReportDetail {
  report: Report
  body: string
  log: ReportLogEntry[]
}

export interface ReportsPage {
  reports: Report[]
  total: number
  page: number
  pageSize: number
}
