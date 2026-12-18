module Main (main) where

import Control.Exception (IOException, try)
import Control.Monad (filterM)
import Data.List (intercalate, partition, sort)
import Data.List.NonEmpty (NonEmpty, nonEmpty, toList)
import qualified Data.ByteString as BS
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Text.Encoding.Error (lenientDecode)
import System.Directory (doesDirectoryExist, listDirectory)
import System.Environment (getArgs)
import System.Exit (ExitCode (ExitFailure), exitWith)
import System.FilePath ((</>))
import System.IO (hPutStrLn, hSetEncoding, stderr, stdout, utf8)
import System.Posix.Files
  ( FileStatus
  , fileMode
  , getFileStatus
  , groupExecuteMode
  , intersectFileModes
  , isRegularFile
  , nullFileMode
  , otherExecuteMode
  , ownerExecuteMode
  , unionFileModes
  )
import System.Posix.Types (FileMode)

data Package = Package
  { pkgName :: !String
  , pkgDesc :: !String
  , pkgMain :: !String
  , pkgBinDir :: !FilePath
  }

main :: IO ()
main = do
  hSetEncoding stdout utf8
  hSetEncoding stderr utf8
  args <- getArgs
  case args of
    (manifestPath : ignorePatterns) -> do
      content <- readFileUtf8 manifestPath
      packages <- case parseManifest (lines content) of
        Right pkgs -> pure pkgs
        Left err -> do
          hPutStrLn stderr err
          exitWith (ExitFailure 1)
      entries <- buildCatalog ignorePatterns packages
      mapM_ (hPutStrLn stdout . renderEntry) entries
    [] -> do
      hPutStrLn stderr "usage: tool-of-the-day-catalog-builder MANIFEST [IGNORE_PATTERN...]"
      exitWith (ExitFailure 2)

parseManifest :: [String] -> Either String [Package]
parseManifest = traverse parseLine . filter (not . null . snd) . zip [1 :: Int ..]
  where
    parseLine (lineNum, line) =
      case splitOn '\t' line of
        [name, desc, mainProgram, binDir] ->
          Right (Package name desc mainProgram binDir)
        _ ->
          Left ("tool-of-the-day: malformed manifest at line " ++ show lineNum)

buildCatalog :: [String] -> [Package] -> IO [(Package, NonEmpty String)]
buildCatalog ignorePatterns = go Set.empty
  where
    go _ [] = pure []
    go !seen (pkg : rest) = do
      (seen', bins) <- collectBins ignorePatterns seen pkg
      entries <- go seen' rest
      pure $ case nonEmpty bins of
        Nothing -> entries
        Just neBins -> (pkg, neBins) : entries

collectBins :: [String] -> Set.Set String -> Package -> IO (Set.Set String, [String])
collectBins ignorePatterns !seen pkg = do
  let dir = pkgBinDir pkg
  exists <- doesDirectoryExist dir
  if not exists
    then pure (seen, [])
    else do
      names <- listDirectory dir
      let candidates =
            [ name
            | name <- sort names
            , visibleName name
            , Set.notMember name seen
            , not (any (`globMatch` name) ignorePatterns)
            ]
      executables <- filterM (isExecutableFile . (dir </>)) candidates
      let (mainBins, otherBins) = partition (== pkgMain pkg) executables
          bins = mainBins ++ otherBins
          !seen' = foldl' (flip Set.insert) seen bins
      pure (seen', bins)
  where
    visibleName ('.' : _) = False
    visibleName _ = True

isExecutableFile :: FilePath -> IO Bool
isExecutableFile path = do
  result <- try (getFileStatus path) :: IO (Either IOException FileStatus)
  pure $ case result of
    Right st ->
      isRegularFile st && intersectFileModes (fileMode st) executeModes /= nullFileMode
    Left _ -> False
  where
    executeModes :: FileMode
    executeModes =
      ownerExecuteMode `unionFileModes` groupExecuteMode `unionFileModes` otherExecuteMode

renderEntry :: (Package, NonEmpty String) -> String
renderEntry (pkg, bins) =
  intercalate "\t" (pkgName pkg : pkgDesc pkg : toList bins)

globMatch :: String -> String -> Bool
globMatch pat0 txt0 = go pat0 txt0 Nothing
  where
    go ('*' : ps) ts _ = go ps ts (Just (ps, ts))
    go ('?' : ps) (_ : ts) star = go ps ts star
    go (p : ps) (t : ts) star | p == t = go ps ts star
    go [] [] _ = True
    go _ _ (Just (ps, _ : ts)) = go ps ts (Just (ps, ts))
    go _ _ _ = False

splitOn :: Char -> String -> [String]
splitOn separator = go
  where
    go text = case break (== separator) text of
      (chunk, []) -> [chunk]
      (chunk, _ : rest) -> chunk : go rest

readFileUtf8 :: FilePath -> IO String
readFileUtf8 path = do
  bytes <- BS.readFile path
  pure (T.unpack (TE.decodeUtf8With lenientDecode bytes))
