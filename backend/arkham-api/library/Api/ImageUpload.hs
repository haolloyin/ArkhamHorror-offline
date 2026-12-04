{- | Where an image somebody uploaded goes: a content-addressed object in the
assets bucket, served from the asset host.

Shared by custom card art ("Api.Handler.Arkham.CustomCards") and the images
attached to a tracker report ("Base.Api.Handler.Reports"). Both want the same
thing -- public bytes under a per-user prefix, named by their own hash so the
same image twice costs one object -- and both want to keep development off the
bucket the whole site's images are served from.
-}
module Api.ImageUpload (
  storeImage,
  imageExtensionFor,
  maxImageBytes,
  defaultAssetHost,
) where

import Amazonka (Error, discover, newEnv, runResourceT, send, toBody)
import Amazonka.S3 (
  BucketName,
  ObjectCannedACL (..),
  ObjectKey (..),
  newHeadObject,
  newPutObject,
 )
import Amazonka.S3.PutObject (putObject_acl, putObject_contentType)
import Control.Lens ((?~))
import Crypto.Hash.SHA256 qualified as SHA256
import Data.ByteString.Base16 qualified as B16
import Relude
import System.Directory (createDirectoryIfMissing)
import UnliftIO.Exception (catch)

import Data.ByteString.Lazy qualified as BSL

-- | Everything the site serves images out of.
assetsBucket :: BucketName
assetsBucket = "arkham-horror-assets"

-- | Where that bucket is read from when nothing else is configured.
defaultAssetHost :: Text
defaultAssetHost = "https://assets.arkhamhorror.app"

{- | The most an upload may weigh. The browser downscales before sending; this
is the backstop, and the number the error message quotes.
-}
maxImageBytes :: Int64
maxImageBytes = 1024 * 1024

{- | The extension an image is stored under.

Anything unrecognised is called a WEBP, which is what the browser converts to
before uploading -- the list is the exceptions to that, not a whitelist.
-}
imageExtensionFor :: Text -> Text
imageExtensionFor = \case
  "image/png" -> "png"
  "image/jpeg" -> "jpg"
  "image/gif" -> "gif"
  "image/avif" -> "avif"
  _ -> "webp"

{- | Put image bytes where they are served from, and say where that is.

@localDir@ is development's answer: a directory the frontend serves itself,
already including whatever per-user segment the prefix ends in, so testing
never writes to the shared bucket. Unset means S3. Either way the caller gets
back an address for the same @prefix@, so what is stored in the database does
not depend on which branch wrote it.

The bytes are not re-encoded or inspected beyond their length -- the caller
decides what it is willing to accept.
-}
storeImage
  :: MonadIO m
  => Maybe FilePath
  -- ^ Where to write instead of S3, if anywhere.
  -> Text
  -- ^ Asset host, for the S3 case.
  -> Text
  -- ^ Key prefix, ending in a slash: @img\/custom\/\<user\>\/@.
  -> Text
  -- ^ Content type, which decides the extension.
  -> LByteString
  -> m Text
storeImage localDir assetHost prefix contentType bytes = do
  let
    filename =
      decodeUtf8 (B16.encode $ SHA256.hashlazy bytes) <> "." <> imageExtensionFor contentType
    key = ObjectKey $ prefix <> filename

  case localDir of
    Just dir -> liftIO do
      createDirectoryIfMissing True dir
      BSL.writeFile (dir <> "/" <> toString filename) bytes
      pure $ "/" <> prefix <> filename
    Nothing -> liftIO do
      env <- newEnv discover
      runResourceT do
        mExisting <-
          catch @_ @Error (Just <$> send env (newHeadObject assetsBucket key)) (\_ -> pure Nothing)
        whenNothing_ mExisting do
          void
            . send env
            $ newPutObject assetsBucket key (toBody bytes)
            & (putObject_acl ?~ ObjectCannedACL_Public_read)
            & (putObject_contentType ?~ contentType)
      pure $ assetHost <> "/" <> prefix <> filename
