{- | The tracker: filing bugs and feature requests, reading them, and the board
they are worked on.

This replaces a GitHub issue and a GitHub project board. The consequences of
that are what shape the endpoints below:

* A reporter needs no account anywhere else, so filing is a POST here and the
  game export is taken by the server rather than handed to the client to paste
  somewhere.
* Everybody can read the tracker, so a report has a public number, and @hidden@
  exists for whatever a public surface attracts. The writes are rate-limited per
  account, which an issue tracker behind somebody else's login did not have to
  be.
* Nothing syncs. There is no sweep, no mirror and no second copy of the truth,
  which is the whole reason for moving: a status here is the status.

The communication log is one stream of 'ReportEvent's -- replies and column
moves together, oldest first -- so a report reads as a conversation. Status
moves are written by the code that performs them, never reconstructed.

Everything that writes to that log also offers to mail it: 'notifySubscribers'
goes out beside the write, to the accounts that turned email on for that one
report and to nobody else. It is off until somebody asks -- a tracker that
starts mailing people because they used it is a tracker they stop filing things
in -- so following a report still gets only the unread badge.

@\/api\/v1\/admin\/...@ is gated on the admin flag by 'Foundation.isAuthorized',
so the admin handlers here do not check it again. They do still need to know
*who* the admin is, for the log.
-}
module Base.Api.Handler.Reports (
  getApiV1ReportsR,
  postApiV1ReportsR,
  getApiV1MyReportsR,
  getApiV1SimilarReportsR,
  getApiV1ReportR,
  postApiV1ReportCommentsR,
  postApiV1ReportReopenR,
  postApiV1ReportImagesR,
  postApiV1ReportSeenR,
  putApiV1ReportSubscriptionR,
  getApiV1AdminReportsR,
  putApiV1AdminReportR,
  deleteApiV1AdminReportR,
  putApiV1AdminReportsOrderR,
  postApiV1AdminReportsImportR,
  deleteApiV1AdminReportEventR,

  -- * Filing from another game's handler
  ReportPost (..),
  ReportAttachment (..),
  noAttachment,
  fileReport,
  tryUploadExport,
) where

import Api.Arkham.Export (generateScenarioExport)
import Api.BugUpload (uploadBugExport)
import Api.ImageUpload (defaultAssetHost, maxImageBytes, storeImage)
import Base.Mail (sendPlainTextEmail)
import Data.Aeson qualified as Aeson
import Data.ByteString.Lazy qualified as BSL
import Data.Char (isAlphaNum)
import Data.Map.Strict qualified as Map
import Data.Text qualified as T
import Data.Time.Clock
import Data.UUID (UUID)
import Data.UUID qualified as UUID
import Database.Esqueleto.Experimental hiding (isNothing)
import Database.Persist qualified as P
import GHC.Records (HasField (..))
import Import hiding (exists, on, update, (!=.), (=.), (==.), (>=.), (||.))
import Json hiding (Success)
import Network.HTTP.Types (status429)
import UnliftIO.Exception qualified as UnliftIO

-- * What the tracker holds

{- | What a report can be. A third kind would be a change to what the tracker
is, which is why the column carries a CHECK for these two and @status@ does not.
-}
reportKinds :: [Text]
reportKinds = ["bug", "feature"]

{- | The board's columns, in the order the board draws them.

The first six are open work and mirror the GitHub project board this replaced,
including the untriaged column that board expressed as "no status". The last
three are endings: @done@ is fixed or built, @declined@ is "not going to", and
@duplicate@ belongs to a report whose 'reportDuplicateOfId' says which one it is
the same as.

@blocked@ comes last of the six rather than beside @in-progress@: the first five
are a pipeline that a card walks left to right, and a column nothing flows
through sat in the middle of it. Blocked work is parked, not between two stages.
-}
reportStatuses :: [Text]
reportStatuses =
  [ "new"
  , "todo"
  , "in-progress"
  , "ready-for-deploy"
  , "pending-deploy"
  , "blocked"
  , "done"
  , "declined"
  , "duplicate"
  ]

-- | The statuses that mean the report is still live work.
openStatuses :: [Text]
openStatuses = ["new", "todo", "in-progress", "ready-for-deploy", "pending-deploy", "blocked"]

{- | The games a report can be about: @lcg@ for the card game, @3ed@ for
Arkham Horror third edition.

The tracker is one tracker -- one table, one numbering, one communication log,
one email path -- and this is only what the two boards are split on. A report
is read, replied to and closed the same way whichever game it came from.
-}
reportProducts :: [Text]
reportProducts = ["lcg", "3ed"]

{- | What a request that says nothing about a game means.

The card game is what the tracker was built for and what every row predating
the split is, so it is also what an older client -- one that does not know
@product@ exists -- keeps getting.
-}
defaultProduct :: Text
defaultProduct = "lcg"

{- | The product a list or board request is asking for.

@all@ is honoured so that one query can still see the whole tracker, and
anything unrecognised falls back to 'defaultProduct' rather than 400ing: this
is a filter on a list, and the wrong one is better answered with the ordinary
board than with an error page.
-}
requestedProduct :: Handler (Maybe Text)
requestedProduct = do
  asked <- lookupGetParam "product"
  pure case asked of
    Just "all" -> Nothing
    Just p | p `elem` reportProducts -> Just p
    _ -> Just defaultProduct

{- | A status as a sentence says it, for the subject line of an email.

Mirrors @reports.status.*@ in the frontend's locale, because a column is called
the same thing wherever somebody is told about it. A status this does not know
is written out as it is stored rather than guessed at -- an unknown column is a
column somebody added today, and the slug is readable enough to carry a subject
line until the pair of them are updated together.
-}
statusLabel :: Text -> Text
statusLabel = \case
  "new" -> "Filed"
  "todo" -> "To do"
  "in-progress" -> "In progress"
  "blocked" -> "Blocked"
  "ready-for-deploy" -> "Ready to deploy"
  "pending-deploy" -> "Deploying"
  "done" -> "Done"
  "declined" -> "Not planned"
  "duplicate" -> "Duplicate"
  other -> other

{- | Where a report is read. Hash-routed, as the frontend is, and absolute,
because this only ever goes into an email.
-}
reportUrl :: Int -> Text
reportUrl number = "https://arkhamhorror.app/#/reports/" <> tshow number

{- | Where a report lands when it is reopened.

The untriaged column, rather than the one it was closed out of: that column was
a judgement about work that has since been finished or turned down, and a report
that has come back has to be looked at again before it means anything.
-}
reopenStatus :: Text
reopenStatus = "new"

{- | The two states a waiting mark can be in, as the board names them.

Derived rather than stored: 'awaitingAnswered' is 'Report.awaitingResponseAt'
with a reply after it, which is a fact about the log and not a second flag for
somebody to keep up to date.
-}
awaitingWaiting, awaitingAnswered :: Text
awaitingWaiting = "waiting"
awaitingAnswered = "answered"

{- | Whether this report is waiting on a reply, and whether one has arrived.

Any reply after the mark counts, not only the reporter's, because a reply from
the board side takes the mark off as it is written -- so by the time this is
read, a comment that is newer than the mark came from somebody else.
-}
awaitingState :: Viewer -> Report -> Maybe UTCTime -> Maybe Text
awaitingState viewer report latestComment = do
  guard viewer.admin
  askedAt <- reportAwaitingResponseAt report
  pure $ if maybe False (> askedAt) latestComment then awaitingAnswered else awaitingWaiting

{- | Take the waiting mark off, because the report has just been acted on.

Empty when there is no mark, so an ordinary edit does not write a column it
would only be setting to what it already is.
-}
clearAwaiting :: Report -> [P.Update Report]
clearAwaiting report =
  [ReportAwaitingResponseAt P.=. Nothing | isJust (reportAwaitingResponseAt report)]

eventComment, eventStatus :: Text
eventComment = "comment"
eventStatus = "status"

-- | How many reports one account may file in a day, and how many replies.
dailyReportLimit, dailyCommentLimit :: Int
dailyReportLimit = 10
dailyCommentLimit = 40

maxTitleLength, maxBodyLength, maxCommentLength :: Int
maxTitleLength = 200
maxBodyLength = 20000
maxCommentLength = 10000

-- | A page of the list. Long enough to skim a column of the board in one.
pageSize :: Int
pageSize = 50

{- | How much of the finished work the board carries.

The columns that are endings only ever grow -- the board this replaced had 456
cards in Done against 44 everywhere else -- and a board is read as a whole or
not at all. The open columns come in full; the closed ones come newest-first and
stop, which is the only part of them anyone looks at.
-}
closedOnBoard :: Int
closedOnBoard = 75

{- | How long an ending stays on the board.

The GitHub project this replaced had a built-in workflow that archived a card a
fortnight after it was closed, and that workflow is the only reason Done was
ever readable there. The same cutoff applies here, and the fortnight is counted
from @updatedAt@ rather than from the move, so a reply on a closed report puts
it back on the board -- a closed report somebody is still talking about is the
one case where an ending is news.

Nothing is archived in the sense of being written down: there is no column, no
sweep and no second copy of the truth, which is what the header of this module
promises. A card that drops off the board is still on the public list under its
status, still at its own number, and still in the author's own list. It has
only stopped being something the board has to carry.
-}
boardArchiveAfter :: NominalDiffTime
boardArchiveAfter = 14 * nominalDay

-- * Wire shapes

{- | A report as any list shows it.

@comments@ and @unread@ are here rather than left to the detail endpoint because
every list wants them: a tracker row that cannot say "three replies, one you
have not read" is a row you have to open to learn anything from.
-}
data ReportRow = ReportRow
  { reportRowId :: ReportId
  , reportRowNumber :: Int
  , reportRowProduct :: Text
  -- ^ Which game it is about, so a list that spans both -- "my reports" -- can
  -- say which board a row belongs to.
  , reportRowKind :: Text
  , reportRowTitle :: Text
  , reportRowStatus :: Text
  , reportRowAuthor :: Maybe Text
  {- ^ Who to show: the account's name, or the recorded one for an imported
  report. Nothing when neither is left.
  -}
  , reportRowAuthorAccount :: Bool
  -- ^ The name above belongs to an account here, rather than to a GitHub login.
  , reportRowBlocking :: Bool
  , reportRowAwaitingResponse :: Maybe Text
  {- ^ 'awaitingWaiting' while the board is waiting to hear back on this
  report, 'awaitingAnswered' once a reply has come in since, and Nothing when
  nobody is waiting on anything. Admin-only: it is a note the board keeps for
  itself about its own queue, and every signed-in player can read the tracker.
  -}
  , reportRowHidden :: Bool
  , reportRowDuplicateOf :: Maybe Int
  , reportRowComments :: Int
  , reportRowUnread :: Bool
  {- ^ Something has happened since this viewer last looked. False on a report
  they do not follow, which is the difference between news and a tracker they
  have not read.
  -}
  , reportRowFollowing :: Bool
  -- ^ They filed it or replied to it, so changes to it are addressed to them.
  , reportRowSubscribed :: Bool
  {- ^ They asked to be emailed about it. Independent of @following@: following
  is something that happened, and this is something they chose.
  -}
  , reportRowGame :: Maybe GameRef
  , reportRowCreatedAt :: UTCTime
  , reportRowUpdatedAt :: UTCTime
  }
  deriving stock Generic

instance ToJSON ReportRow where
  toJSON = genericToJSON $ aesonOptions $ Just "reportRow"
  toEncoding = genericToEncoding $ aesonOptions $ Just "reportRow"

{- | The game a report was filed from, as far as it can still be told.

@step@ is where the game was when the report was written and @currentStep@ is
where it is now, which is the only honest way to say how much has happened
since: a reporter who played on for forty steps has given the fix a moving
target. @id@ and @currentStep@ go empty when the game itself is gone; @name@ and
@step@ were copied onto the report at filing and stay.

A third-edition report fills the same fields from its table -- @name@ is the
table's, @step@ its version at filing, @currentStep@ its version now -- and
carries @tableId@ where the card game carries @id@. So a reader that knows
nothing about either game still gets the same five answers, and @id@ being empty
is not on its own a game that has been deleted.

@exportUrl@ and @tableId@ are admin-only. Every signed-in player can read the
tracker; an export is the whole game state, including hands nobody at that table
chose to show the rest of the site, and a table id is the address of one.
-}
data GameRef = GameRef
  { gameRefId :: Maybe ArkhamGameId
  , gameRefTableId :: Maybe UUID
  , gameRefName :: Maybe Text
  , gameRefStep :: Maybe Int
  , gameRefCurrentStep :: Maybe Int
  , gameRefExportUrl :: Maybe Text
  }
  deriving stock Generic

instance ToJSON GameRef where
  toJSON = genericToJSON $ aesonOptions $ Just "gameRef"
  toEncoding = genericToEncoding $ aesonOptions $ Just "gameRef"

-- | One entry of the communication log.
data ReportLogEntry = ReportLogEntry
  { reportLogEntryId :: ReportEventId
  , reportLogEntryKind :: Text
  , reportLogEntryAuthor :: Maybe Text
  , reportLogEntryAuthorAccount :: Bool
  , reportLogEntryAdmin :: Bool
  -- ^ So a reply from whoever is fixing it reads as one.
  , reportLogEntryBody :: Maybe Text
  , reportLogEntryStatus :: Maybe Text
  , reportLogEntryCreatedAt :: UTCTime
  }
  deriving stock Generic

instance ToJSON ReportLogEntry where
  toJSON = genericToJSON $ aesonOptions $ Just "reportLogEntry"
  toEncoding = genericToEncoding $ aesonOptions $ Just "reportLogEntry"

-- | One report in full: the row, its opening post, and its log.
data ReportDetail = ReportDetail
  { reportDetailReport :: ReportRow
  , reportDetailBody :: Text
  , reportDetailLog :: [ReportLogEntry]
  }
  deriving stock Generic

instance ToJSON ReportDetail where
  toJSON = genericToJSON $ aesonOptions $ Just "reportDetail"
  toEncoding = genericToEncoding $ aesonOptions $ Just "reportDetail"

{- | A page of the list.

@total@ is the whole filtered set rather than the page, so the list can say how
many there are without fetching them. The two vocabularies come along so the
filters are drawn from what the server accepts instead of a copy of it.
-}
data ReportsResponse = ReportsResponse
  { reportsResponseReports :: [ReportRow]
  , reportsResponseTotal :: Int
  , reportsResponsePage :: Int
  , reportsResponsePageSize :: Int
  , reportsResponseStatuses :: [Text]
  , reportsResponseKinds :: [Text]
  }
  deriving stock Generic

instance ToJSON ReportsResponse where
  toJSON = genericToJSON $ aesonOptions $ Just "reportsResponse"
  toEncoding = genericToEncoding $ aesonOptions $ Just "reportsResponse"

{- | The board.

Every card in one list with the column order beside it, rather than an object
per column: an empty column still has to be drawn, and a card that moves then
changes one field instead of moving between two arrays.
-}
data BoardResponse = BoardResponse
  { boardResponseReports :: [ReportRow]
  , boardResponseStatuses :: [Text]
  , boardResponseOpenStatuses :: [Text]
  }
  deriving stock Generic

instance ToJSON BoardResponse where
  toJSON = genericToJSON $ aesonOptions $ Just "boardResponse"
  toEncoding = genericToEncoding $ aesonOptions $ Just "boardResponse"

-- * Reading

{- | The public list.

Defaults to open reports, newest activity first, because that is the question
the page is for: what is wrong with the site right now. @?status=all@,
@?status=closed@ or a single column narrow it, @?kind=@ and @?q=@ narrow
further, and @?sort=new@ orders by when things were filed instead.

Hidden reports are left out for everyone but an admin. A report's own author
still reaches theirs by its number, which is the link they were given.
-}
getApiV1ReportsR :: Handler ReportsResponse
getApiV1ReportsR = do
  viewer <- getViewer
  product' <- requestedProduct
  kind <- lookupGetParam "kind"
  status <- lookupGetParam "status"
  query <- fmap T.strip <$> lookupGetParam "q"
  ordering <- lookupGetParam "sort"
  page <- max 1 . fromMaybe 1 . (readMaybe . T.unpack =<<) <$> lookupGetParam "page"
  let
    productFilter r = [r.product ==. val p | p <- toList product']
    kindFilter r = case kind of
      Just k | k `elem` reportKinds -> [r.kind ==. val k]
      _ -> []
    statusFilter r = case status of
      Just "all" -> []
      Just "closed" -> [not_ (r.status `in_` valList openStatuses)]
      Just s | s `elem` reportStatuses -> [r.status ==. val s]
      _ -> [r.status `in_` valList openStatuses]
    {- Lowered on both sides rather than matched with ILIKE, as the admin user
    search does: somebody looking for a bug types what they remember of it, not
    the case it was written in. -}
    textFilter r = case query of
      Just q
        | not (T.null q) ->
            let fragment = (%) ++. val (T.toLower q) ++. (%)
             in [(lower_ r.title `like` fragment) ||. (lower_ r.body `like` fragment)]
      _ -> []
    visibility r = [r.hidden ==. val False | not viewer.admin]
    conditions r = productFilter r <> kindFilter r <> statusFilter r <> textFilter r <> visibility r
    sorting r = case ordering of
      Just "new" -> [desc r.createdAt]
      _ -> [desc r.updatedAt]
  (rows, total) <- runDB do
    rows <- select do
      r <- from $ table @Report
      traverse_ where_ (conditions r)
      orderBy (sorting r)
      limit (fromIntegral pageSize)
      offset (fromIntegral ((page - 1) * pageSize))
      pure r
    counted <- select do
      r <- from $ table @Report
      traverse_ where_ (conditions r)
      pure (countRows @Int)
    pure (rows, maybe 0 unValue (listToMaybe counted))
  reports <- decorate viewer rows
  pure
    ReportsResponse
      { reportsResponseReports = reports
      , reportsResponseTotal = total
      , reportsResponsePage = page
      , reportsResponsePageSize = pageSize
      , reportsResponseStatuses = reportStatuses
      , reportsResponseKinds = reportKinds
      }

{- | The reports this account follows: the ones it filed, and the ones it
replied to.

What the nav badge and the home-page panel are drawn from, so it is ordered by
activity and keeps closed ones. "Your bug is fixed" is the most useful thing the
tracker can tell somebody, and it only reaches them if a report stays on their
list after it is closed.
-}
getApiV1MyReportsR :: Handler [ReportRow]
getApiV1MyReportsR = do
  viewer <- getViewer
  userId <- getRequestUserId
  rows <- runDB $ select do
    r <- from $ table @Report
    where_
      $ (r.authorId ==. val (Just userId))
      ||. exists do
        e <- from $ table @ReportEvent
        where_ $ e.reportId ==. r.id &&. e.userId ==. val (Just userId)
    orderBy [desc r.updatedAt]
    limit (fromIntegral pageSize)
    pure r
  decorate viewer rows

{- | Reports that look like the one somebody is about to file.

Asked for while they type, so that the question a tracker exists to answer --
"has this been said already?" -- is put to them while it can still change what
they do, rather than by a duplicate marker three days later.

Closed reports are in scope, and that is the point: "fixed in a version you are
not on yet" and "we are not going to" are both better answers than filing
again, and neither one is on the open list.

Matched on words rather than on the string, because nobody writes a title the
way the last person wrote it. Candidates are everything sharing a word with
what has been typed; the ranking is done here rather than in SQL, since the
table is hundreds of rows and a scoring expression built per term is a page of
esqueleto to say what one fold says.
-}
getApiV1SimilarReportsR :: Handler [ReportRow]
getApiV1SimilarReportsR = do
  viewer <- getViewer
  {- Scoped to one game, because this is shown while somebody is filing: a
  third edition reporter offered a card game bug has been asked to read
  something that cannot be their duplicate. -}
  product' <- requestedProduct
  typed <- fromMaybe "" <$> lookupGetParam "q"
  let terms = similarityTerms typed
  if null terms
    then pure []
    else do
      candidates <- runDB $ select do
        r <- from $ table @Report
        let
          mentions t =
            let fragment = (%) ++. val t ++. (%)
             in (lower_ r.title `like` fragment) ||. (lower_ r.body `like` fragment)
        where_ $ foldr (\t rest -> mentions t ||. rest) (val False) terms
        traverse_ where_ [r.product ==. val p | p <- toList product']
        traverse_ where_ [r.hidden ==. val False | not viewer.admin]
        orderBy [desc r.updatedAt]
        limit (fromIntegral candidateLimit)
        pure r
      let
        ranked =
          sortOn (Down . fst)
            $ filter ((>= minimumScore) . fst) [(similarity terms (entityVal r), r) | r <- candidates]
      decorate viewer (map snd (take suggestionLimit ranked))

-- | How many rows the ranking reads, and how many of them are offered.
candidateLimit, suggestionLimit :: Int
candidateLimit = 200
suggestionLimit = 5

{- | What a report has to score before it is worth interrupting somebody with.

One word in a title and anything else: one word on its own is a coincidence --
a tracker full of reports called "Test" answers every search that has the word
test anywhere in it -- and two of their words is the point at which two people
are plausibly describing the same thing.
-}
minimumScore :: Int
minimumScore = titleWeight + bodyWeight

{- | A word in the title counts for more than the same word in the body. A
title is what the filer chose to call the thing; a body mentions everything
that happened to be on the table at the time.
-}
titleWeight, bodyWeight :: Int
titleWeight = 3
bodyWeight = 1

{- | The words worth matching on, out of whatever has been typed so far.

Short words and the ones every report here uses carry no signal and would match
the whole tracker, so they go. What is left is deduplicated and capped: a long
description would otherwise build a query with a hundred branches in it.

Everything that is not a letter or a digit becomes a space, which also means no
term can reach LIKE carrying a wildcard of its own.
-}
similarityTerms :: Text -> [Text]
similarityTerms typed =
  take maxTerms
    $ ordNub
    $ filter worthMatching
    $ T.words
    $ T.map (\c -> if isAlphaNum c then c else ' ')
    $ T.toLower
    $ T.take maxTyped typed
 where
  worthMatching word = T.length word >= 4 && word `notElem` tooCommon

maxTerms, maxTyped :: Int
maxTerms = 12
maxTyped = 500

{- | Words that are in half the tracker, so matching on them says nothing: the
ordinary English ones, and the few this whole site is about.
-}
tooCommon :: [Text]
tooCommon =
  [ "that"
  , "this"
  , "with"
  , "when"
  , "from"
  , "have"
  , "been"
  , "they"
  , "them"
  , "then"
  , "than"
  , "there"
  , "their"
  , "would"
  , "could"
  , "should"
  , "about"
  , "after"
  , "before"
  , "which"
  , "while"
  , "where"
  , "because"
  , "game"
  , "games"
  , "card"
  , "cards"
  , "arkham"
  ]

-- | How much a report looks like what is being typed.
similarity :: [Text] -> Report -> Int
similarity terms report =
  sum
    [ if term `T.isInfixOf` title
        then titleWeight
        else
          if term `T.isInfixOf` body
            then bodyWeight
            else 0
    | term <- terms
    ]
 where
  title = T.toLower (reportTitle report)
  body = T.toLower (reportBody report)

-- | One report by its public number, with its communication log.
getApiV1ReportR :: Int -> Handler ReportDetail
getApiV1ReportR number = do
  viewer <- getViewer
  entity <- requireReport viewer number
  detail viewer entity

-- * Filing and replying

data ReportPost = ReportPost
  { reportPostKind :: Text
  , reportPostProduct :: Text
  {- ^ Which game it is about. Sent by the client that is filing -- third
  edition's own tracker sends @3ed@ -- and absent from anything older, which
  is the card game.
  -}
  , reportPostTitle :: Text
  , reportPostBody :: Text
  , reportPostBlocking :: Bool
  , reportPostGameId :: Maybe ArkhamGameId
  {- ^ The game it is about. Sent rather than inferred, because a report can be
  filed from anywhere, and the export is only taken when there is a game to take
  it from.
  -}
  }

instance FromJSON ReportPost where
  parseJSON = withObject "ReportPost" \o ->
    ReportPost
      <$> o
      .: "kind"
      <*> o
      .:? "product"
      .!= defaultProduct
      <*> o
      .: "title"
      <*> o
      .: "body"
      <*> o
      .:? "blocking"
      .!= False
      <*> o
      .:? "gameId"

{- | What a report says about the game it came from, once that has been resolved
and the export is up.

Plain scalars on purpose. Another game's handler fills this in and hands it to
'fileReport' -- see "Api.Handler.ThirdEdition" -- so the dependency runs that
way round and nothing here has to know what a third-edition table is.

@attachmentGameId@ and @attachmentTableId@ are the two kinds of game a report
can be about, and exactly one of them is ever set. Only the handler that owns
the thing can set it: 'ReportPost' carries no table id, so a client posting to
@\/reports@ cannot claim a table it is not sitting at.
-}
data ReportAttachment = ReportAttachment
  { attachmentGameId :: Maybe ArkhamGameId
  , attachmentTableId :: Maybe UUID
  , attachmentName :: Maybe Text
  , attachmentStep :: Maybe Int
  , attachmentExportUrl :: Maybe Text
  }

-- | A report about no game at all, and the base of every record update above.
noAttachment :: ReportAttachment
noAttachment =
  ReportAttachment
    { attachmentGameId = Nothing
    , attachmentTableId = Nothing
    , attachmentName = Nothing
    , attachmentStep = Nothing
    , attachmentExportUrl = Nothing
    }

{- | File a report.

The export is taken here rather than by the client: it is the one part of a
report nobody can retype, and leaving it to a second call means a report filed
without it whenever that call is the one that fails. A game may only be attached
by somebody sitting at it -- an export is the whole game state, and a game id is
not a secret.

An export that will not upload does not lose the report. The reporter has
written the thing we most need; a missing file is a reply asking them how to
reproduce it, not a 500.
-}
postApiV1ReportsR :: Handler ReportDetail
postApiV1ReportsR = do
  userId <- getRequestUserId
  post <- requireCheckJsonBody
  fileReport userId post do
    game <- traverse (attachedGame userId) (reportPostGameId post)
    export <- join <$> traverse (uploadExport . fst) game
    pure
      noAttachment
        { attachmentGameId = fst <$> game
        , attachmentName = snd . snd <$> game
        , attachmentStep = fst . snd <$> game
        , attachmentExportUrl = export
        }

{- | Write the report, whichever game it is about.

The half of filing that is the tracker's rather than any one game's: what a
report may say, how many of them an account may file, the number it gets, and
the row. Third edition's own handler calls this too, with its table's export
already up -- that way the shared tracker never has to know what a table is.

The attachment is an action rather than a value so that it is resolved /after/
the report has been checked and the rate limit has passed: taking a multi-megabyte
export off a game to answer a filing with a 429 is work nobody asked for.
-}
fileReport :: UserId -> ReportPost -> Handler ReportAttachment -> Handler ReportDetail
fileReport userId post resolveAttachment = do
  kind <- checkedKind (reportPostKind post)
  product' <- checkedProduct (reportPostProduct post)
  title <- checkedText "A report needs a title" maxTitleLength (reportPostTitle post)
  body <- checkedText "A report needs a description" maxBodyLength (reportPostBody post)
  now <- liftIO getCurrentTime
  recent <-
    runDB
      $ P.count
        [ ReportAuthorId P.==. Just userId
        , ReportCreatedAt P.>. addUTCTime (negate nominalDay) now
        ]
  when (recent >= dailyReportLimit)
    $ sendResponseStatus status429 ("That is a lot of reports for one day. Try again tomorrow." :: Text)
  attachment <- resolveAttachment
  (reportId, report) <- runDB do
    {- The number and the insert have to be one transaction, and the lock is
    what stops two reports filed at once from reading the same maximum and
    colliding on UniqueReportNumber. SHARE UPDATE EXCLUSIVE conflicts with
    itself, so filings serialize, but not with the ROW EXCLUSIVE that writes
    take, so triage and replies are not blocked behind somebody filing. -}
    rawExecute "LOCK TABLE reports IN SHARE UPDATE EXCLUSIVE MODE" []
    highest <- select do
      r <- from $ table @Report
      pure (max_ r.number)
    let
      report =
        Report
          { reportNumber = maybe 1 (+ 1) (unValue =<< listToMaybe highest)
          , reportProduct = product'
          , reportKind = kind
          , reportTitle = title
          , reportBody = body
          , reportStatus = "new"
          , reportAuthorId = Just userId
          , reportAuthorName = Nothing
          , reportBlocking = reportPostBlocking post
          , reportDuplicateOfId = Nothing
          , reportHidden = False
          , reportGameId = attachmentGameId attachment
          , reportGameTableId = attachmentTableId attachment
          , reportGameName = attachmentName attachment
          , reportGameStep = attachmentStep attachment
          , reportExportUrl = attachmentExportUrl attachment
          , -- Nobody is waiting on a reply to a report nobody has read yet.
            reportAwaitingResponseAt = Nothing
          , reportPosition = 0
          , reportCreatedAt = now
          , reportUpdatedAt = now
          }
    reportId <- P.insert report
    pure (reportId, report)
  -- Filed is seen: the badge is for what has happened since, and nobody is
  -- behind on their own words.
  markSeen userId reportId now
  viewer <- getViewer
  row <- single viewer (Entity reportId report)
  pure $ ReportDetail row body []

newtype CommentPost = CommentPost {commentPostBody :: Text}

instance FromJSON CommentPost where
  parseJSON = withObject "CommentPost" \o -> CommentPost <$> o .: "body"

{- | Reply to a report.

Anyone signed in may: the tracker is public, and "I have this too, and here is
what I was doing" is the reply that fixes bugs. Replying touches the report,
which puts it back at the top of the list and marks it unread for everyone else
following it.

A reply from an admin takes the waiting mark off, because it is the board
asking again rather than the answer it was waiting for. That is also what lets
'awaitingState' treat any later reply as the answer without having to ask who
wrote it.
-}
postApiV1ReportCommentsR :: Int -> Handler ReportDetail
postApiV1ReportCommentsR number = do
  userId <- getRequestUserId
  viewer <- getViewer
  entity@(Entity reportId report) <- requireReport viewer number
  post <- requireCheckJsonBody
  body <- checkedText "A reply needs something in it" maxCommentLength (commentPostBody post)
  now <- liftIO getCurrentTime
  checkCommentRate userId now
  runDB do
    P.insert_
      ReportEvent
        { reportEventReportId = reportId
        , reportEventUserId = Just userId
        , reportEventAuthorName = Nothing
        , reportEventKind = eventComment
        , reportEventBody = Just body
        , reportEventStatus = Nothing
        , reportEventCreatedAt = now
        }
    P.update reportId
      $ (ReportUpdatedAt P.=. now)
      : [u | viewer.admin, u <- clearAwaiting report]
  markSeen userId reportId now
  notifySubscribers
    viewer
    entity
    ("New reply on report #" <> tshow number)
    [ viewer.name <> " replied to #" <> tshow number <> " \"" <> reportTitle report <> "\":"
    , ""
    , body
    ]
  entity' <- runDB $ get404 reportId
  detail viewer (Entity reportId entity')

newtype ReopenPost = ReopenPost {reopenPostBody :: Maybe Text}

instance FromJSON ReopenPost where
  parseJSON = withObject "ReopenPost" \o -> ReopenPost <$> o .:? "body"

{- | Reopen a closed report, with the reply that says why.

Anyone signed in may, for the reason anyone signed in may reply: "this is still
happening" is something said about a report that was closed, and whoever still
has the bug is usually not whoever filed it. What bounds it is that there is
nothing to reopen until somebody closes it, and the move goes into the log under
the name of whoever made it, like every other move.

The reply and the move are one request, so the conversation reads in the order
it happened: the reply is what the move is an answer to, and a client sending
two requests could land them either way round or only the first. The reply is
otherwise the same reply as 'postApiV1ReportCommentsR' -- same ceiling, same
daily cap -- and optional, because "this is still broken" is sometimes the whole
of what there is to say.

A report that was a duplicate stops being one. The reporter saying it is not the
same thing as the other one is most of why this endpoint exists, and keeping the
link would leave the page calling an open report a duplicate of something.
-}
postApiV1ReportReopenR :: Int -> Handler ReportDetail
postApiV1ReportReopenR number = do
  userId <- getRequestUserId
  viewer <- getViewer
  entity@(Entity reportId report) <- requireReport viewer number
  when (reportStatus report `elem` openStatuses)
    $ invalidArgs ["Report #" <> tshow number <> " is already open"]
  post <- requireCheckJsonBody
  now <- liftIO getCurrentTime
  comment <- case T.strip <$> reopenPostBody post of
    Just typed | not (T.null typed) -> do
      checkCommentRate userId now
      Just <$> checkedText "A reply needs something in it" maxCommentLength typed
    _ -> pure Nothing
  {- A hair after the reply: the log orders on the timestamp alone, and a move
  written in the same instant as the reply explaining it could read either way
  round. -}
  let movedAt = addUTCTime 0.001 now
  runDB do
    for_ comment \body ->
      P.insert_
        ReportEvent
          { reportEventReportId = reportId
          , reportEventUserId = Just userId
          , reportEventAuthorName = Nothing
          , reportEventKind = eventComment
          , reportEventBody = Just body
          , reportEventStatus = Nothing
          , reportEventCreatedAt = now
          }
    P.insert_
      ReportEvent
        { reportEventReportId = reportId
        , reportEventUserId = Just userId
        , reportEventAuthorName = Nothing
        , reportEventKind = eventStatus
        , reportEventBody = Nothing
        , reportEventStatus = Just reopenStatus
        , reportEventCreatedAt = movedAt
        }
    P.update
      reportId
      $ [ ReportStatus P.=. reopenStatus
        , ReportDuplicateOfId P.=. Nothing
        , -- To the top of the column it has come back to, as a move by hand does.
          ReportPosition P.=. 0
        , ReportUpdatedAt P.=. movedAt
        ]
      -- A move is a move, whoever made it: the card has changed, so the
      -- waiting mark goes with it, exactly as a move across the board does.
      <> clearAwaiting report
  markSeen userId reportId movedAt
  {- One mail for the pair of them: a reopen is one thing that happened, and
  the reply is the reason it did. -}
  notifySubscribers
    viewer
    entity
    ("Report #" <> tshow number <> " was reopened")
    ( case comment of
        Nothing -> [viewer.name <> " reopened #" <> tshow number <> " \"" <> reportTitle report <> "\"."]
        Just body ->
          [ viewer.name <> " reopened #" <> tshow number <> " \"" <> reportTitle report <> "\", and said:"
          , ""
          , body
          ]
    )
  entity' <- runDB $ get404 reportId
  detail viewer (Entity reportId entity')

{- | Where an image attached to a report is stored, under the account that
uploaded it.

The name is a hash of the bytes, so the same screenshot pasted into two replies
is one object, and the per-user segment keeps one account from writing over
another's by uploading the same bytes.
-}
reportImagePrefix :: UserId -> Text
reportImagePrefix userId = "img/reports/" <> toPathPiece userId <> "/"

{- | Upload an image to put in a report or a reply.

Nothing is attached to anything by this: it stores the bytes and answers with
the address, which the writer puts in their text like any other link and the
reader's page draws in place. A reply is still only the words it holds, so an
image taken out of the text is gone from the conversation, and deleting a reply
needs to know nothing about what it referenced.

Anyone signed in may, for the reason anyone signed in may reply -- a screenshot
is the reply that fixes bugs. What bounds it is the daily cap on replies: an
image nobody can post is an image nobody uploads twice.
-}
postApiV1ReportImagesR :: Handler Text
postApiV1ReportImagesR = do
  userId <- getRequestUserId
  (_, files) <- runRequestBody
  file <- case files of
    (_, f) : _ -> pure f
    [] -> invalidArgs ["No image uploaded"]
  let contentType = fileContentType file
  unless ("image/" `T.isPrefixOf` contentType) $ invalidArgs ["Not an image"]
  bytes <- BSL.fromStrict <$> fileSourceByteString file
  -- The browser downscales before uploading; this is the backstop.
  when (BSL.length bytes > maxImageBytes) $ invalidArgs ["Image is larger than 1MB"]
  imageDir <- getsApp (appReportImageDir . appSettings)
  assetHost <- fromMaybe defaultAssetHost <$> getsApp (appAssetHost . appSettings)
  let localDir = fmap (\dir -> dir <> "/" <> T.unpack (toPathPiece userId)) imageDir
  storeImage localDir assetHost (reportImagePrefix userId) contentType bytes

{- | Mark a report read.

Separate from the detail read because the two answer different things: the page
is opened by anyone, and only the person it is addressed to has a badge to
clear. Clearing it is idempotent.
-}
postApiV1ReportSeenR :: Int -> Handler Aeson.Value
postApiV1ReportSeenR number = do
  userId <- getRequestUserId
  viewer <- getViewer
  Entity reportId _ <- requireReport viewer number
  now <- liftIO getCurrentTime
  markSeen userId reportId now
  pure $ Aeson.object ["seen" Aeson..= True]

newtype SubscriptionPut = SubscriptionPut {subscriptionPutSubscribed :: Bool}

instance FromJSON SubscriptionPut where
  parseJSON = withObject "SubscriptionPut" \o -> SubscriptionPut <$> o .: "subscribed"

{- | Ask to be emailed when a report changes, or stop.

Off until somebody asks, including on a report they filed themselves. A tracker
that starts mailing people because they used it is a tracker people learn to
file nothing in; the unread badge is what everybody gets without agreeing to
anything.

Per report rather than an account-wide preference, because that is the unit
somebody actually cares about: the bug that is stopping their campaign is worth
an email, and the forty others they have replied to are not.

Carries the whole state rather than toggling, so the same request sent twice
leaves the same answer -- a flaky connection on a switch should not be able to
land it upside down.
-}
putApiV1ReportSubscriptionR :: Int -> Handler Aeson.Value
putApiV1ReportSubscriptionR number = do
  viewer <- getViewer
  Entity reportId _ <- requireReport viewer number
  wanted <- subscriptionPutSubscribed <$> requireCheckJsonBody
  now <- liftIO getCurrentTime
  runDB
    $ void
    $ P.upsertBy
      (UniqueReportView reportId viewer.userId)
      ReportView
        { reportViewReportId = reportId
        , reportViewUserId = viewer.userId
        , reportViewViewedAt = now
        , reportViewSubscribed = wanted
        }
      [ReportViewSubscribed P.=. wanted]
  pure $ Aeson.object ["subscribed" Aeson..= wanted]

-- * The board

{- | The board: every open card, and the last of the finished ones.

One read for the whole thing, because a board is only useful as a whole and the
counts a column shows have to come from the same snapshot as its cards or they
contradict each other. The endings are cut short twice over: 'boardArchiveAfter'
drops the ones nothing has happened to in a fortnight, and 'closedOnBoard' caps
what is left.
-}
getApiV1AdminReportsR :: Handler BoardResponse
getApiV1AdminReportsR = do
  viewer <- getViewer
  product' <- requestedProduct
  now <- liftIO getCurrentTime
  let
    archivedBefore = addUTCTime (negate boardArchiveAfter) now
    {- One board shows one game's reports. `closedOnBoard` is a limit per
    board, so it has to be applied after this rather than to the two games
    together -- otherwise third edition's archive is whatever is left once the
    card game has filled the quota. -}
    ofProduct r = [r.product ==. val p | p <- toList product']
  rows <- runDB do
    open <- select do
      r <- from $ table @Report
      where_ $ r.status `in_` valList openStatuses
      traverse_ where_ (ofProduct r)
      orderBy [asc r.position, desc r.createdAt]
      pure r
    closed <- select do
      r <- from $ table @Report
      where_
        $ not_ (r.status `in_` valList openStatuses)
        &&. r.updatedAt >=. val archivedBefore
      traverse_ where_ (ofProduct r)
      orderBy [asc r.position, desc r.updatedAt]
      limit (fromIntegral closedOnBoard)
      pure r
    pure (open <> closed)
  reports <- decorate viewer rows
  pure $ BoardResponse reports reportStatuses openStatuses

data ReportPut = ReportPut
  { reportPutStatus :: Maybe Text
  , reportPutKind :: Maybe Text
  , reportPutDuplicateOf :: Maybe (Maybe Int)
  {- ^ Two layers: the key left out leaves the link alone, and @null@ takes it
  off. Read with '.:!' for the reason "Base.Api.Handler.Notifications" gives.
  -}
  , reportPutHidden :: Maybe Bool
  , reportPutBlocking :: Maybe Bool
  , reportPutAwaitingResponse :: Maybe Bool
  {- ^ Put the waiting mark on, or take it off by hand. Sent on its own: any
  other change in the same request clears the mark instead, which is the rule
  the board works by -- see 'putApiV1AdminReportR'.
  -}
  }

instance FromJSON ReportPut where
  parseJSON = withObject "ReportPut" \o ->
    ReportPut
      <$> o
      .:? "status"
      <*> o
      .:? "kind"
      <*> o
      .:! "duplicateOf"
      <*> o
      .:? "hidden"
      <*> o
      .:? "blocking"
      <*> o
      .:? "awaitingResponse"

{- | Move a card, or change what it is.

A status change writes an event, so the reporter watches it happen in the same
stream as the replies, and mails whoever asked to be told; nothing else here
does either, because nothing else is addressed to them. A card moved into a
column goes to the top of it, which is where the thing just decided about
belongs.

Anything else in this request takes the waiting mark off. A card that has moved
is a card somebody has just dealt with, and a mark that survived that would go
on saying the board is waiting on an answer to a question it has stopped
asking.

Sending a field the report already agrees with does nothing at all -- no event,
no mail, no @updatedAt@ -- and still answers 200 with the card as it stands.
Setting the same column twice is ordinary for a caller that is not a person
(@/investigate-report@ claims its card on every run), and the two wrong answers
to it are a 400, which would stop the caller, and a write, which would tell
everybody following the report that something happened.
-}
putApiV1AdminReportR :: ReportId -> Handler ReportRow
putApiV1AdminReportR reportId = do
  viewer <- getViewer
  let adminId = viewer.userId
  report <- runDB $ get404 reportId
  edit <- requireCheckJsonBody
  status <- traverse checkedStatus (reportPutStatus edit)
  kind <- traverse checkedKind (reportPutKind edit)
  duplicateOf <- traverse (traverse (resolveDuplicate reportId)) (reportPutDuplicateOf edit)
  now <- liftIO getCurrentTime
  let
    {- Whether the request named a field at all, which is a different question
    from whether it changed anything: naming none is the 400 below, and naming
    only what is already true is the no-op. -}
    requested =
      isJust status
        || isJust kind
        || isJust duplicateOf
        || isJust (reportPutHidden edit)
        || isJust (reportPutBlocking edit)
        || isJust (reportPutAwaitingResponse edit)
    -- Each field as far as it differs from what is stored.
    moved = status >>= \s -> s <$ guard (s /= reportStatus report)
    rekinded = kind >>= \k -> k <$ guard (k /= reportKind report)
    relinked = duplicateOf >>= \d -> d <$ guard (d /= reportDuplicateOfId report)
    rehidden = reportPutHidden edit >>= \h -> h <$ guard (h /= reportHidden report)
    reblocked = reportPutBlocking edit >>= \b -> b <$ guard (b /= reportBlocking report)
    changes =
      catMaybes
        [ (ReportStatus P.=.) <$> moved
        , (ReportKind P.=.) <$> rekinded
        , (ReportDuplicateOfId P.=.) <$> relinked
        , (ReportHidden P.=.) <$> rehidden
        , (ReportBlocking P.=.) <$> reblocked
        , {- To the top of whatever column it landed in: the reorder endpoint
          writes positions from 1 up, so anything below that is first. -}
          (ReportPosition P.=. 0) <$ moved
        ]
    {- Setting the mark is its own act and nothing else in the request; any
    other change clears it. Both write the same column, so they are decided
    here rather than left to fight it out in the update list. -}
    marking = case reportPutAwaitingResponse edit of
      Just True -> [ReportAwaitingResponseAt P.=. Just now]
      Just False -> [ReportAwaitingResponseAt P.=. Nothing]
      Nothing -> if null changes then [] else clearAwaiting report
    {- A mark set or taken off on its own leaves @updatedAt@ alone. It is the
    board's note to itself: touching the report would push it back to the top
    of the public list and show as unread to everyone following it, which
    announces to the reporter that something happened when nothing did. -}
    touched = [ReportUpdatedAt P.=. now | not (null changes)]
    updates = touched <> changes <> marking
  unless requested
    $ invalidArgs
      [ "Nothing to change: send a status, a kind, a duplicateOf, hidden, blocking or awaitingResponse"
      ]
  updated <- runDB do
    for_ moved \s ->
      P.insert_
        ReportEvent
          { reportEventReportId = reportId
          , reportEventUserId = Just adminId
          , reportEventAuthorName = Nothing
          , reportEventKind = eventStatus
          , reportEventBody = Nothing
          , reportEventStatus = Just s
          , reportEventCreatedAt = now
          }
    if null updates then pure report else P.updateGet reportId updates
  {- Nothing to have seen where nothing happened, and marking it seen anyway
  would take this admin's own unread flag off a report whose news is somebody
  else's reply. -}
  unless (null updates) $ markSeen adminId reportId now
  {- The report as it now is, not as it was: the same request may have hidden
  it, and who may be told depends on that. -}
  for_ moved $ notifyMoved viewer (Entity reportId updated)
  single viewer (Entity reportId updated)

{- | Tell the report's subscribers it has moved.

The one piece of news the tracker makes on its own: a reply is somebody writing
to them, and a column is the answer to the thing they filed.
-}
notifyMoved :: Viewer -> Entity Report -> Text -> Handler ()
notifyMoved viewer entity@(Entity _ report) status =
  notifySubscribers
    viewer
    entity
    ("Report #" <> tshow number <> " is now " <> label)
    [ viewer.name <> " moved #" <> tshow number <> " \"" <> reportTitle report <> "\" to " <> label <> "."
    ]
 where
  number = reportNumber report
  label = statusLabel status

data OrderPut = OrderPut
  { orderPutStatus :: Text
  , orderPutIds :: [ReportId]
  }

instance FromJSON OrderPut where
  parseJSON = withObject "OrderPut" \o -> OrderPut <$> o .: "status" <*> o .: "ids"

{- | Reorder one column.

The whole column arrives in order and its positions are written 1..n. Sending
the list rather than one card's new neighbours is what keeps positions from
needing fractions, and makes a reorder idempotent: the same list written twice
is the same column.

Cards named here are also moved into the column, so a drag between columns is
one call. A card that moves writes a status event like any other move, and
loses its waiting mark for the same reason a move through 'putApiV1AdminReportR'
does; one that only slides past its neighbours writes nothing, since where a
card sits in a column is not news for the person who filed it.
-}
putApiV1AdminReportsOrderR :: Handler Aeson.Value
putApiV1AdminReportsOrderR = do
  viewer <- getViewer
  let adminId = viewer.userId
  order <- requireCheckJsonBody
  status <- checkedStatus (orderPutStatus order)
  now <- liftIO getCurrentTime
  let ids = orderPutIds order
  moved <- runDB do
    known <-
      Map.fromList
        . map (\(Entity k r) -> (k, r))
        <$> P.selectList [ReportId P.<-. ids] []
    catMaybes <$> forM (zip [1 :: Int ..] ids) \(index, reportId) ->
      case Map.lookup reportId known of
        Nothing -> pure Nothing
        Just previous -> do
          let changed = reportStatus previous /= status
          when changed do
            P.insert_
              ReportEvent
                { reportEventReportId = reportId
                , reportEventUserId = Just adminId
                , reportEventAuthorName = Nothing
                , reportEventKind = eventStatus
                , reportEventBody = Nothing
                , reportEventStatus = Just status
                , reportEventCreatedAt = now
                }
          P.update reportId
            $ (ReportPosition P.=. fromIntegral index)
            : [ u
              | changed
              , u <- [ReportStatus P.=. status, ReportUpdatedAt P.=. now] <> clearAwaiting previous
              ]
          pure $ Entity reportId previous <$ guard changed
  -- Same reason as above: a move is not news for whoever made it.
  for_ moved \(Entity reportId _) -> markSeen adminId reportId now
  for_ moved \entity -> notifyMoved viewer entity status
  pure $ Aeson.object ["ordered" Aeson..= length ids, "moved" Aeson..= length moved]

{- | Delete a report outright.

For spam, not for triage: a report that was read and turned down is @declined@,
which keeps the answer where the person who asked it can find it. 'reportHidden'
is the middle ground. Events and views go with it.
-}
deleteApiV1AdminReportR :: ReportId -> Handler Aeson.Value
deleteApiV1AdminReportR reportId = do
  void $ runDB $ get404 reportId
  runDB $ P.delete reportId
  pure $ Aeson.object ["deleted" Aeson..= reportId]

{- | Delete one entry of a communication log.

Only a reply: a status move is a record of something that happened, and the log
is not a place where that can be made untrue. Taking a reply down leaves the
report's @updatedAt@ alone -- a deletion is not news for anyone following it.
-}
deleteApiV1AdminReportEventR :: ReportEventId -> Handler Aeson.Value
deleteApiV1AdminReportEventR eventId = do
  event <- runDB $ get404 eventId
  unless (reportEventKind event == eventComment)
    $ invalidArgs ["Only a reply can be taken down; a status change is a record of what happened"]
  runDB $ P.delete eventId
  pure $ Aeson.object ["deleted" Aeson..= eventId]

-- * Importing what GitHub already holds

data IssueImport = IssueImport
  { issueImportNumber :: Int
  , issueImportTitle :: Text
  , issueImportBody :: Text
  , issueImportAuthor :: Maybe Text
  , issueImportState :: Text
  -- ^ @OPEN@ or @CLOSED@, as the GitHub API spells it.
  , issueImportStateReason :: Maybe Text
  -- ^ @COMPLETED@, @NOT_PLANNED@ or @DUPLICATE@, for a closed issue.
  , issueImportColumn :: Maybe Text
  -- ^ The project board's Status field, verbatim: @In Progress@ and such.
  , issueImportLabels :: [Text]
  , issueImportCreatedAt :: UTCTime
  , issueImportUpdatedAt :: Maybe UTCTime
  , issueImportComments :: [CommentImport]
  }

instance FromJSON IssueImport where
  parseJSON = withObject "IssueImport" \o ->
    IssueImport
      <$> o
      .: "number"
      <*> o
      .: "title"
      <*> o
      .:? "body"
      .!= ""
      <*> o
      .:? "author"
      <*> o
      .:? "state"
      .!= "OPEN"
      <*> o
      .:? "stateReason"
      <*> o
      .:? "column"
      <*> o
      .:? "labels"
      .!= []
      <*> o
      .: "createdAt"
      <*> o
      .:? "updatedAt"
      <*> o
      .:? "comments"
      .!= []

data CommentImport = CommentImport
  { commentImportAuthor :: Maybe Text
  , commentImportBody :: Text
  , commentImportCreatedAt :: UTCTime
  }

instance FromJSON CommentImport where
  parseJSON = withObject "CommentImport" \o ->
    CommentImport <$> o .:? "author" <*> o .:? "body" .!= "" <*> o .: "createdAt"

newtype ImportPost = ImportPost {importPostIssues :: [IssueImport]}

instance FromJSON ImportPost where
  parseJSON = withObject "ImportPost" \o -> ImportPost <$> o .: "issues"

{- | Take the GitHub issues that are still open and make them reports.

Fed by @scripts/export-github-issues.sh@, which is the only part of this that
needs a GitHub token: the import itself is an ordinary admin write, so it can be
run against whichever environment the admin is signed in to without anything
here holding a credential.

Each issue keeps its number, so @#61@ goes on meaning what it meant, and new
reports are numbered above the highest imported one. Authorship cannot be kept
-- a GitHub login is not an account here -- so the reporter is recorded in the
text and 'reportAuthorId' is left empty, which also means an imported report has
nobody to send badges to. Replies come across the same way.

Idempotent by number: a second run adds what is new and leaves the rest, so an
import that half-failed can simply be run again.
-}
postApiV1AdminReportsImportR :: Handler Aeson.Value
postApiV1AdminReportsImportR = do
  post <- requireCheckJsonBody
  existing <-
    runDB
      $ map (reportNumber . entityVal)
      <$> P.selectList [] [P.Asc ReportNumber]
  let fresh = filter ((`notElem` existing) . issueImportNumber) (importPostIssues post)
  imported <- forM fresh \issue -> do
    gameId <- resolveImportedGame (issueImportBody issue)
    let
      report =
        Report
          { reportNumber = issueImportNumber issue
          , -- The GitHub issues this imports all predate third edition.
            reportProduct = defaultProduct
          , reportKind = importedKind issue
          , reportTitle = T.take maxTitleLength (issueImportTitle issue)
          , reportBody = T.take maxBodyLength (importedBody issue)
          , reportStatus = importedStatus issue
          , reportAuthorId = Nothing
          , reportAuthorName = issueImportAuthor issue
          , reportBlocking = "blocks game" `elem` map T.toLower (issueImportLabels issue)
          , reportDuplicateOfId = Nothing
          , reportHidden = False
          , reportGameId = gameId
          , -- Every imported issue is the card game's: third edition had no
            -- tables while the tracker was still on GitHub.
            reportGameTableId = Nothing
          , reportGameName = Nothing
          , reportGameStep = Nothing
          , reportExportUrl = lineValue "file:" (issueImportBody issue)
          , -- Not a thing GitHub recorded, so an imported issue arrives unmarked.
            reportAwaitingResponseAt = Nothing
          , reportPosition = 0
          , reportCreatedAt = issueImportCreatedAt issue
          , reportUpdatedAt = fromMaybe (issueImportCreatedAt issue) (issueImportUpdatedAt issue)
          }
    runDB do
      reportId <- P.insert report
      for_ (issueImportComments issue) \c ->
        P.insert_
          ReportEvent
            { reportEventReportId = reportId
            , reportEventUserId = Nothing
            , reportEventAuthorName = commentImportAuthor c
            , reportEventKind = eventComment
            , reportEventBody = Just (T.take maxCommentLength (commentImportBody c))
            , reportEventStatus = Nothing
            , reportEventCreatedAt = commentImportCreatedAt c
            }
    pure (issueImportNumber issue)
  pure
    $ Aeson.object
      [ "imported" Aeson..= imported
      , "skipped" Aeson..= (length (importPostIssues post) - length imported)
      ]

-- | A feature request if it was labelled as one, otherwise a bug.
importedKind :: IssueImport -> Text
importedKind issue
  | any (`elem` ["enhancement", "feature", "feature request"]) labels = "feature"
  | otherwise = "bug"
 where
  labels = map T.toLower (issueImportLabels issue)

{- | Where an imported issue lands.

A closed issue goes to the ending its close reason names. An open one takes its
board column, or @new@ when it had none -- which is what "no status" on that
board meant.
-}
importedStatus :: IssueImport -> Text
importedStatus issue
  | T.toUpper (issueImportState issue) == "CLOSED" = case T.toUpper <$> issueImportStateReason issue of
      Just "NOT_PLANNED" -> "declined"
      Just "DUPLICATE" -> "duplicate"
      _ -> "done"
  | otherwise = fromMaybe "new" (columnStatus =<< issueImportColumn issue)

-- | A project board column spelled as a status here.
columnStatus :: Text -> Maybe Text
columnStatus column =
  let slug = T.replace " " "-" (T.toLower (T.strip column))
   in slug <$ guard (slug `elem` reportStatuses)

{- | The issue's text, with a line saying where it came from.

The old template wrote @game:@ and @file:@ lines into the body, and they are
left in: the game link is worth keeping readable, and the attribution line is
the only remaining record of who filed it.
-}
importedBody :: IssueImport -> Text
importedBody issue =
  T.strip (issueImportBody issue)
    <> "\n\nImported from GitHub issue #"
    <> tshow (issueImportNumber issue)
    <> "."

{- | The game an imported issue was filed from, if it is still here.

The URL of the game the reporter was in was written into the body as a @game:@
line. Only set when that game still exists: a dangling reference would not pass
the foreign key, and a game from two years ago usually does not.
-}
resolveImportedGame :: Text -> Handler (Maybe ArkhamGameId)
resolveImportedGame body = case lineValue "game:" body >>= gameIdFromUrl of
  Nothing -> pure Nothing
  Just gameId -> do
    found <- runDB $ P.get gameId
    pure $ gameId <$ found

{- | The game id in a game URL.

Every piece of the URL is tried rather than the last path segment, because the
links in these bodies are not all the same shape: the app routes on a fragment,
so a game is @\/#\/games\/<id>@, and some of them arrived with a tracking query
in front of that. A UUID anywhere in the URL is the id.
-}
gameIdFromUrl :: Text -> Maybe ArkhamGameId
gameIdFromUrl url =
  fmap ArkhamGameKey
    $ listToMaybe
    $ mapMaybe UUID.fromText
    $ T.split (`elem` ['/', '?', '#', '&', '=']) url

-- | The value of a @prefix: value@ line, wherever it sits in a body.
lineValue :: Text -> Text -> Maybe Text
lineValue prefix body =
  fmap (T.strip . T.drop (T.length prefix))
    $ find (T.isPrefixOf prefix)
    $ map T.stripStart
    $ T.lines body

-- * Shared pieces

{- | Who is asking, and whether they are an admin.

Every read here is behind a signed-in account -- the site is invite-only, so
there is no anonymous reader to serve -- but the viewer is carried around rather
than re-read, because three separate things depend on it: what is visible, what
is unread, and whether the export link comes along.
-}
data Viewer = Viewer
  { viewerUserId :: UserId
  , viewerAdmin :: Bool
  , viewerName :: Text
  -- ^ What an email calls them when it says who replied or who moved the card.
  }

instance HasField "admin" Viewer Bool where
  getField = viewerAdmin

instance HasField "userId" Viewer UserId where
  getField = viewerUserId

instance HasField "name" Viewer Text where
  getField = viewerName

getViewer :: Handler Viewer
getViewer = do
  userId <- getRequestUserId
  user <- runDB $ P.get userId
  pure $ Viewer userId (maybe False userAdmin user) (maybe "Someone" userUsername user)

{- | A report by its public number.

A hidden one is reachable by its author and by an admin, and is a 404 to
everyone else: the number is in a URL somebody was given, and a 403 would tell
them the report exists.
-}
requireReport :: Viewer -> Int -> Handler (Entity Report)
requireReport viewer number = do
  mReport <- runDB $ P.getBy (UniqueReportNumber number)
  case mReport of
    Nothing -> notFound
    Just entity@(Entity _ report)
      | not (reportHidden report) -> pure entity
      | viewer.admin -> pure entity
      | reportAuthorId report == Just viewer.userId -> pure entity
      | otherwise -> notFound

{- | The game to attach, and what to copy off it.

Only a game this account has a seat at: an export is the whole game state, and a
game id travels in URLs. The name and step are read now and stored, because the
report has to go on saying what it was about once the game is deleted.
-}
attachedGame :: UserId -> ArkhamGameId -> Handler (ArkhamGameId, (Int, Text))
attachedGame userId gameId = do
  rows <- runDB do
    void $ getBy404 (UniquePlayer userId gameId)
    {- Projected rather than fetched: `current_data` is a TOASTed blob of tens of
    kilobytes and none of it is wanted here. -}
    select do
      g <- from $ table @ArkhamGame
      where_ $ g.id ==. val gameId
      pure (g.step, g.name)
  case rows of
    [] -> notFound
    (Value step, Value name) : _ -> pure (gameId, (step, name))

{- | Upload the game's export, or give back nothing.

Deliberately swallows the failure -- see 'postApiV1ReportsR'. The export is the
best evidence a report can carry and still not worth the report itself.
-}
uploadExport :: ArkhamGameId -> Handler (Maybe Text)
uploadExport gameId = do
  export <- generateScenarioExport gameId
  tryUploadExport "" (tshow gameId) (encode export)

{- | Put an export in the bug bucket, or give back nothing and say so in the log.

The swallowed failure is the point, and the reason this is shared rather than
written once per game: whichever handler is filing, a bucket that cannot be
reached must cost the report its attachment and not the report. @what@ only
names the thing in that log line.
-}
tryUploadExport :: Text -> Text -> LByteString -> Handler (Maybe Text)
tryUploadExport prefix what body = do
  result <- UnliftIO.tryAny $ uploadBugExport prefix body
  case result of
    Right url -> pure (Just url)
    Left err -> do
      putStrLn $ "could not upload a bug export for " <> toString what <> ": " <> show err
      pure Nothing

-- | A report with everything its page shows.
detail :: Viewer -> Entity Report -> Handler ReportDetail
detail viewer entity@(Entity reportId report) = do
  row <- single viewer entity
  log' <- reportLog reportId
  pure $ ReportDetail row (reportBody report) log'

-- | The communication log, oldest first, which is how a conversation reads.
reportLog :: ReportId -> Handler [ReportLogEntry]
reportLog reportId = do
  rows <- runDB $ select do
    (e :& u) <-
      from
        $ table @ReportEvent
        `leftJoin` table @User
          `on` (\(e :& u) -> e.userId ==. u.id)
    where_ $ e.reportId ==. val reportId
    orderBy [asc e.createdAt]
    pure (e, u)
  pure
    [ ReportLogEntry
        { reportLogEntryId = entityKey e
        , reportLogEntryKind = reportEventKind (entityVal e)
        , reportLogEntryAuthor =
            (userUsername . entityVal <$> u) <|> reportEventAuthorName (entityVal e)
        , reportLogEntryAuthorAccount = isJust u
        , reportLogEntryAdmin = maybe False (userAdmin . entityVal) u
        , reportLogEntryBody = reportEventBody (entityVal e)
        , reportLogEntryStatus = reportEventStatus (entityVal e)
        , reportLogEntryCreatedAt = reportEventCreatedAt (entityVal e)
        }
    | (e, u) <- rows
    ]

-- | One report, decorated the way a list decorates it.
single :: Viewer -> Entity Report -> Handler ReportRow
single viewer entity = do
  rows <- decorate viewer [entity]
  case rows of
    row : _ -> pure row
    [] -> notFound

{- | Turn report rows into what the wire wants: author names, reply counts,
unread marks, and the state of the game each one came from.

Everything is looked up for the whole page at once rather than per row. A
tracker page is fifty reports, and fifty of anything per row is how a list page
becomes the slowest thing on a site.
-}
decorate :: Viewer -> [Entity Report] -> Handler [ReportRow]
decorate _ [] = pure []
decorate viewer entities = do
  let
    reports = map entityVal entities
    ids = map entityKey entities
    authorIds = ordNub $ mapMaybe reportAuthorId reports
    gameIds = ordNub $ mapMaybe reportGameId reports
    tableIds = map ThirdEditionTableKey . ordNub $ mapMaybe reportGameTableId reports
    duplicateIds = ordNub $ mapMaybe reportDuplicateOfId reports
  (authors, counts, views, steps, versions, duplicates, followed) <- runDB do
    authors <-
      Map.fromList
        . map (\(Entity k u) -> (k, userUsername u))
        <$> P.selectList [UserId P.<-. authorIds] []
    {- How many replies, and when the last one landed. The same grouped scan
    answers both, and the second is what turns a waiting card into an answered
    one -- see 'awaitingState'. -}
    counts <-
      Map.fromList
        . map (\(Value k, Value n, Value latest) -> (k, (n, latest)))
        <$> select do
          e <- from $ table @ReportEvent
          where_ $ e.reportId `in_` valList ids &&. e.kind ==. val eventComment
          groupBy e.reportId
          pure (e.reportId, countRows @Int, max_ e.createdAt)
    {- The whole row rather than its timestamp: a viewer's state on a report is
    when they last looked AND whether they want it mailed to them, and both are
    read off the same row. -}
    views <-
      Map.fromList
        . map (\(Entity _ v) -> (reportViewReportId v, v))
        <$> P.selectList
          [ReportViewUserId P.==. viewer.userId, ReportViewReportId P.<-. ids]
          []
    {- The step each linked game is on now. Projected, so the games' blobs are
    left where they are. -}
    steps <-
      Map.fromList
        . map (\(Value k, Value s) -> (k, s))
        <$> select do
          g <- from $ table @ArkhamGame
          where_ $ g.id `in_` valList gameIds
          pure (g.id, g.step)
    {- And the version each linked third-edition table is on now, which is the
    same question as the step above. The payload is left where it is: the lobby
    lifts `version` out beside it for exactly this kind of read. -}
    versions <-
      Map.fromList
        . map (\(Value k, Value v) -> (k, v))
        <$> select do
          t <- from $ table @ThirdEditionTable
          where_ $ t.id `in_` valList tableIds
          pure (t.id, t.version)
    duplicates <-
      Map.fromList
        . map (\(Entity k r) -> (k, reportNumber r))
        <$> P.selectList [ReportId P.<-. duplicateIds] []
    {- Followed means addressed to you: you filed it, or you have replied to it.
    Only then can there be news on it. -}
    followed <-
      map unValue <$> select do
        e <- from $ table @ReportEvent
        where_ $ e.reportId `in_` valList ids &&. e.userId ==. val (Just viewer.userId)
        groupBy e.reportId
        pure e.reportId
    pure (authors, counts, views, steps, versions, duplicates, followed)
  pure
    [ let report = entityVal entity
          reportId = entityKey entity
          mine = Map.lookup reportId views
          replies = Map.lookup reportId counts
          latestComment = snd =<< replies
          following =
            reportAuthorId report == Just viewer.userId || reportId `elem` followed
       in ReportRow
            { reportRowId = reportId
            , reportRowNumber = reportNumber report
            , reportRowProduct = reportProduct report
            , reportRowKind = reportKind report
            , reportRowTitle = reportTitle report
            , reportRowStatus = reportStatus report
            , reportRowAuthor =
                ((`Map.lookup` authors) =<< reportAuthorId report)
                  <|> reportAuthorName report
            , reportRowAuthorAccount = isJust (reportAuthorId report)
            , reportRowBlocking = reportBlocking report
            , reportRowAwaitingResponse = awaitingState viewer report latestComment
            , reportRowHidden = reportHidden report
            , reportRowDuplicateOf = (`Map.lookup` duplicates) =<< reportDuplicateOfId report
            , reportRowComments = maybe 0 fst replies
            , reportRowUnread =
                following
                  && maybe True ((< reportUpdatedAt report) . reportViewViewedAt) mine
            , reportRowFollowing = following
            , reportRowSubscribed = maybe False reportViewSubscribed mine
            , reportRowGame = gameOf viewer steps versions report
            , reportRowCreatedAt = reportCreatedAt report
            , reportRowUpdatedAt = reportUpdatedAt report
            }
    | entity <- entities
    ]

{- | What is left to say about the game a report came from.

Nothing at all when it was filed without one. The step it was filed at survives
the game, so a report whose game has been deleted still says where it happened.

The card game's current step and third edition's current table version are the
same answer read from two tables, so whichever of the two the report points at
is the one asked.
-}
gameOf :: Viewer -> Map ArkhamGameId Int -> Map ThirdEditionTableId Int -> Report -> Maybe GameRef
gameOf viewer steps versions report
  | isNothing (reportGameId report)
  , isNothing (reportGameTableId report)
  , isNothing (reportGameName report)
  , isNothing (reportGameStep report)
  , isNothing (reportExportUrl report) =
      Nothing
  | otherwise =
      Just
        GameRef
          { gameRefId = reportGameId report
          , gameRefTableId = if viewer.admin then reportGameTableId report else Nothing
          , gameRefName = reportGameName report
          , gameRefStep = reportGameStep report
          , gameRefCurrentStep =
              ((`Map.lookup` steps) =<< reportGameId report)
                <|> ((`Map.lookup` versions) . ThirdEditionTableKey =<< reportGameTableId report)
          , gameRefExportUrl = if viewer.admin then reportExportUrl report else Nothing
          }

-- | Record that this account has seen the report as it stands.
markSeen :: UserId -> ReportId -> UTCTime -> Handler ()
markSeen userId reportId now =
  runDB
    $ void
    $ P.upsertBy
      (UniqueReportView reportId userId)
      ReportView
        { reportViewReportId = reportId
        , reportViewUserId = userId
        , reportViewViewedAt = now
        , -- Seeing a report is not asking to be mailed about it.
          reportViewSubscribed = False
        }
      [ReportViewViewedAt P.=. now]

{- | Email everyone who asked to be told, about something that has just happened.

Not whoever did it: they were there. Subscription is the whole of the audience
-- following a report gets the unread badge and nothing else -- so this sends to
nobody at all until somebody has turned it on, which is the default.

A hidden report only reaches the people who can still read it. A mail about a
report that answers the reader with a 404 is worse than no mail, and 'hidden' is
what the tracker does with whatever a public surface attracts.

Sent after the write and never able to undo it: 'sendPlainTextEmail' swallows
its own failures, because a reply that is in the log is in the log whether or
not somebody's mail host was reachable.
-}
notifySubscribers :: Viewer -> Entity Report -> Text -> [Text] -> Handler ()
notifySubscribers viewer (Entity reportId report) subject body = do
  recipients <- runDB $ select do
    (v :& u) <-
      from
        $ table @ReportView
        `innerJoin` table @User
          `on` (\(v :& u) -> v.userId ==. u.id)
    where_
      $ v.reportId
      ==. val reportId
      &&. v.subscribed
      &&. v.userId
        !=. val viewer.userId
    pure (u.id, u.email, u.admin)
  let
    canRead userId admin =
      not (reportHidden report) || admin || reportAuthorId report == Just userId
    addresses =
      [ email
      | (Value userId, Value email, Value admin) <- recipients
      , canRead userId admin
      ]
  unless (null addresses) do
    token <- getsYesod $ appMailtrapApiToken . appSettings
    for_ addresses \address ->
      sendPlainTextEmail token address subject "Report Update" (body <> signature)
 where
  signature =
    [ ""
    , reportUrl (reportNumber report)
    , ""
    , "You are getting this because you asked for email updates on this report."
    , "The same page turns them off again."
    ]

{- | Turn away a reply from an account that has written its day's worth.

Counted over replies rather than over requests, so the one a reopen carries
counts as what it is: the cap is on how much one account can write into other
people's reports in a day.
-}
checkCommentRate :: UserId -> UTCTime -> Handler ()
checkCommentRate userId now = do
  recent <-
    runDB
      $ P.count
        [ ReportEventUserId P.==. Just userId
        , ReportEventKind P.==. eventComment
        , ReportEventCreatedAt P.>. addUTCTime (negate nominalDay) now
        ]
  when (recent >= dailyCommentLimit)
    $ sendResponseStatus status429 ("That is a lot of replies for one day. Try again tomorrow." :: Text)

checkedKind :: Text -> Handler Text
checkedKind raw = do
  let kind = T.toLower (T.strip raw)
  unless (kind `elem` reportKinds)
    $ invalidArgs ["Unknown kind: " <> kind <> ". Use one of " <> T.intercalate ", " reportKinds]
  pure kind

{- | The game a filing says it is about.

Unlike 'requestedProduct', which filters a list and can fall back, this one
400s: a report filed under a game that does not exist would land on no board
and be found by nobody.
-}
checkedProduct :: Text -> Handler Text
checkedProduct raw = do
  let product' = T.toLower (T.strip raw)
  unless (product' `elem` reportProducts)
    $ invalidArgs ["Unknown product: " <> product' <> ". Use one of " <> T.intercalate ", " reportProducts]
  pure product'

checkedStatus :: Text -> Handler Text
checkedStatus raw = do
  let status = T.toLower (T.strip raw)
  unless (status `elem` reportStatuses)
    $ invalidArgs ["Unknown status: " <> status <> ". Use one of " <> T.intercalate ", " reportStatuses]
  pure status

-- | The report a @duplicateOf@ number names, which cannot be the report itself.
resolveDuplicate :: ReportId -> Int -> Handler ReportId
resolveDuplicate reportId number = do
  mReport <- runDB $ P.getBy (UniqueReportNumber number)
  case mReport of
    Nothing -> invalidArgs ["There is no report #" <> tshow number]
    Just (Entity otherId _)
      | otherId == reportId -> invalidArgs ["A report cannot be a duplicate of itself"]
      | otherwise -> pure otherId

checkedText :: Text -> Int -> Text -> Handler Text
checkedText missing longest raw = do
  let text = T.strip raw
  when (T.null text) $ invalidArgs [missing]
  when (T.length text > longest) $ invalidArgs ["That is too long"]
  pure text
