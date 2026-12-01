# Arkham Horror Third Edition (3ed)

A second game — the Arkham Horror *board* game, third edition — shares this
repo's backend, accounts and websocket rooms, but has its own engine and its
own frontend, served from `3ed.arkhamhorror.app`.

## Pieces

| Where | What |
|---|---|
| `backend/ah3e/` | The engine: a standalone Haskell package (`AH3e.*`), pure `Game -> Either EngineError Game`. `dev/` holds a single-player dev viewer (`stack exec ah3e-dev`, port 3100). |
| `backend/arkham-api/library/ThirdEdition/` | Tables (lobby + game) and where they're stored. |
| `backend/arkham-api/library/Api/Handler/ThirdEdition.hs` | The `/api/v1/3ed/...` endpoints and the table websocket. |
| `frontend-3ed/` | The Vue app. `npm run dev` serves it on :8081, proxying `/api` to :3002. |
| `frontend-3ed/public/img/ah3e/` | Art (gitignored, on the CDN under `img/ah3e/`). `make fetch-images-3ed` downloads it. |

## Accounts

There is no separate registration. The main frontend keeps its sign-in token
in an `arkham-token` cookie (`Domain=.arkhamhorror.app` in production, via the
`AUTH_COOKIE_DOMAIN` build arg; host-only locally, so every port shares it),
falling back to localStorage. `frontend-3ed` reads the same cookie and sends
the usual `Authorization: Token …` header. Signed-out players are sent to the
main site to sign in.

## Linking to it from the main site

Off by default. `THIRD_EDITION_URL` (`third-edition-url` in `settings.yml`)
reaches the client through `GET /api/v1/site-settings`, the way the Discord
invite does, and draws `frontend/src/components/ThirdEditionPanel.vue` as a
panel in the home page's right-hand feed. Unset -- development and the offline
package, neither of which serves 3ed -- and no panel is rendered at all, so
whether the two games know about each other is a deployment's choice rather than
a release. In production it is terraform's `app_third_edition_url`, and setting
it rolls the pods on its own.

The panel is drawn only for a signed-in player: the two apps share accounts, so
signing in here is what makes following the link worth anything, and a
signed-out visitor would only land on 3ed's "sign in on the main site" screen
and have to come back. To see it locally, start the API with
`THIRD_EDITION_URL=http://localhost:8081` and run `frontend-3ed` on :8081.

## Reports

Bugs and feature requests filed from 3ed go to the shared tracker on the main
site -- one `reports` table, one numbering, one communication log, one email
path -- distinguished by `reports.product`, which is `lcg` for the card game
and `3ed` here. The split is only what the two **boards** are drawn from:
`/admin/board` and `/admin/board-3ed` are the same `AdminBoard.vue` under two
routes, each reading `GET /api/v1/admin/reports?product=...`.

Nothing about the tracker is 3ed-specific on the server. This app reads
`GET /api/v1/reports?product=3ed`, and a report about nothing in particular is
filed with `product: '3ed'` (`createReport` in `frontend-3ed/src/api.ts` adds
it); everything else -- the report page, replies, reopening, the unread mark --
is the ordinary endpoint.

A report **about a table** is filed through third edition's own endpoint,
`POST /api/v1/3ed/tables/<id>/file-bug`, which is the 3e counterpart of
`POST /api/v1/reports` with a `gameId`. It takes `{kind, title, body,
blocking}`, refuses anyone not seated at the table, takes the export itself,
and then calls `fileReport` -- exported from `Base/Api/Handler/Reports.hs` --
to write the row. So the dependency runs 3ed -> tracker and the shared tracker
never has to know what a table is; deleting 3ed leaves `fileReport` working.

What lands is shaped exactly like a card-game report. `reports.game_table_id`
holds the table (a plain `uuid`, deliberately no foreign key -- see the
migration), `game_name` the table's name, `game_step` its version at filing and
`export_url` the export; `decorate` reads the table's `version` for
`currentStep` the same way it reads a game's `step`. `report.game` is therefore
a real reference on a 3e report, which is what lets every downstream consumer
-- `.claude/scripts/arkham-reports.sh export`, `/investigate-report`, the
board's attachment marker -- work on both games with no special case. It also
keeps the export admin-only, which it was not while its URL sat in a body that
every signed-in player can read.

One consequence for the main site: a 3e report's `game.id` is always null, so
"this game no longer exists" is gated on `tableId` being empty too
(`frontend/src/views/Report.vue`), and the open-the-game chip becomes an
open-the-table link built from `thirdEditionUrl`.

Players read and answer their reports inside this app (`/#/reports` and
`/#/reports/:number`, `views/ReportsScreen.vue` and `views/ReportScreen.vue`),
reached from the lobby header, which badges how many have something new. They
still appear in the main site's "my reports" panel, tagged, since that list is
everything one account follows across both games -- but the main site's public
`/reports` list is the card game's only.

## Tables

A table is a lobby of 1–6 seats; seat *n* is the engine's `PlayerId n`. The
host starts it once every seat is taken (one user may hold several seats).
Only a seat's holder can answer its questions; any seated player can undo, and
use debug actions on tables created with debug on.

Tables live in Postgres, one row each in `arkham_third_edition_tables`, with
the undo history in `arkham_third_edition_history`. The whole table rides in a
`payload` jsonb column -- the engine owns that shape and changes it often, so
only what the lobby queries (host, started, version) is lifted out beside it.
An update takes the row's write lock for its transaction, so two pods answering
the same table queue up rather than race. A table nobody has touched in thirty
days is deleted, swept along by the next table anyone creates.

They used to live in Redis (`ah3e:table:<id>` and friends), which cost a game
every time the key was evicted under `allkeys_lru`, expired, or failed to
decode after a deploy. `importRedisTables` brings any that are still there
across at startup, once; it and `newRedisStore` can go a deploy or two later.

Every change is published to the table's room (Redis channel
`ah3e-<table id>`), whose websocket is a read-only feed; moves go over REST.
Clients keep whichever copy of the table has the higher `version`. None of
this touches the Arkham rooms, their Redis registry, or the heartbeat.

## Deploy

- The Docker image builds `frontend-3ed` in its own stage into
  `/opt/arkham/src/frontend-3ed/dist`.
- `prod.nginxconf` serves it for `server_name 3ed.arkhamhorror.app` (the exact
  name wins over the `.arkhamhorror.app` wildcard) and on port 3001 for
  docker-compose, where there's no hostname to route on.
- `terraform/ingress.tf` adds `3ed.<domain>` to the Let's Encrypt certificate.
  DNS: a `CNAME 3ed -> arkhamhorror.app.` in the DigitalOcean zone, created
  before `terraform apply`.

## Images

`frontend-3ed/image-manifest.json` is generated alongside the main one by
`make generate-manifest`; `make sync-images` / `sync-and-manifest` upload
`frontend-3ed/public/img/ah3e` to `s3://arkham-horror-assets/img/ah3e`;
`scripts/fetch-assets.sh` puts `img/ah3e/` keys back under `frontend-3ed/public`
(targets `en`, `en+<lang>`, `all` and `3ed`).

## Removing it

Delete `backend/ah3e`, `frontend-3ed`, `backend/arkham-api/library/ThirdEdition`,
`Api/Handler/ThirdEdition.hs`, `Entity/Arkham/ThirdEditionTable.hs` and this
file, drop the two `arkham_third_edition_*` tables, then undo the small hooks:

- `backend/stack.yaml` (`- ah3e`), `backend/arkham-api/package.yaml` (`- ah3e`),
  `Model.hs` (the `ThirdEditionTable` export)
- `config/routes` (the `/3ed` block), `Foundation.hs` (`appThirdEditionRooms`,
  `appThirdEditionStore`), `Application.hs` (their setup and the handler import)
- `Dockerfile` (the `frontend-3ed` stage, its `COPY --from`, the `ah3e`
  `package.yaml` copy, port 3001), `prod.nginxconf` (the second server block),
  `docker-compose.yml` (port 3001, the two `frontend-3ed` mounts)
- `scripts/boot` (the `3ed` server and the `THIRD_EDITION_URL` it hands the
  api), `Makefile` (`fetch-images-3ed`, the 3ed line
  in `sync-images`, and `ah3e/library ah3e/dev` in `WATCH_SRC` so the watch loops
  rebuild on engine edits), `scripts/` (`generate-manifest.cjs` app list,
  `sync-and-manifest.sh`, `check-manifest.sh`, `fetch-assets.sh`)
- `terraform/ingress.tf` (the `3ed.` domain), `terraform/app.tf` and
  `terraform/variables.tf` (`THIRD_EDITION_URL` /
  `app_third_edition_url`), `.gitignore` (`frontend-3ed/public/img/`)
- the tracker split: `reports.product` (migration `add_product_to_reports`) and
  its uses -- `reportProducts`/`defaultProduct`/`requestedProduct`/
  `checkedProduct` in `Base/Api/Handler/Reports.hs`, the `AdminBoard3ed` route
  and the board's product switcher, `admin.board3ed` and
  `reports.board.products.*` in the locale, and this app's `/reports` routes,
  views and api calls. Left in place, every report simply reads as the card
  game's again.
- the tracker's table reference: `reports.game_table_id` (migration
  `add_table_to_reports`) and, in `Base/Api/Handler/Reports.hs`, the
  `ThirdEditionTable` version lookup in `decorate` plus `gameRefTableId` and
  the `versions` half of `gameOf`. `fileReport`, `ReportAttachment` and
  `tryUploadExport` stay -- they are the card game's filing path too, and only
  the 3ed caller goes. On the main site, `tableId` in `ReportGame`
  (`frontend/src/arkham/api.ts`) and the `gameGone`/`tableUrl` computeds and
  the open-the-table chip in `frontend/src/views/Report.vue`, plus
  `reports.game.openTable` in the locale.
- the agent tooling: `$ARKHAM_PRODUCT` / `list -p` in
  `.claude/scripts/arkham-reports.sh` and the third-edition branch in
  `.claude/commands/investigate-report.md`.
- the link out: `frontend/src/components/ThirdEditionPanel.vue`, its line and
  `hasFeed` clause in `frontend/src/views/Home.vue`, `thirdEditionUrl` in
  `frontend/src/stores/site_settings.ts` and in
  `Base/Api/Handler/Settings.hs`, `appThirdEditionUrl` in `Settings.hs`,
  `third-edition-url` in `config/settings.yml`, and `home.thirdEdition` in
  `frontend/src/locales/en/base.json`

The shared sign-in cookie (`frontend/src/authToken.ts`) is worth keeping for
any future subdomain.
