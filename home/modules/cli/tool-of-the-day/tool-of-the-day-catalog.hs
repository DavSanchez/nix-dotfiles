module Main (main) where

import Control.Monad (filterM)
import Data.List (intercalate, sort)
import qualified Data.ByteString as BS
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Text.Encoding.Error (lenientDecode)
import System.Directory (doesDirectoryExist, doesFileExist, listDirectory)
import System.Environment (getArgs)
import System.Exit (ExitCode (ExitFailure), exitWith)
import System.FilePath ((</>))
import System.IO (hPutStrLn, hSetEncoding, stderr, stdout, utf8)
import System.Posix.Files (fileAccess)

data Package = Package
  { pkgName :: String
  , pkgDesc :: String
  , pkgMain :: String
  , pkgBinDir :: String
  }

main :: IO ()
main = do
  hSetEncoding stdout utf8
  hSetEncoding stderr utf8
  args <- getArgs
  case args of
    (manifestPath : ignorePatterns) -> do
      content <- readFileUtf8 manifestPath
      packages <- parseManifest (lines content)
      entries <- buildCatalog ignorePatterns packages
      mapM_ (hPutStrLn stdout . renderEntry) entries
    [] -> do
      hPutStrLn stderr "usage: tool-of-the-day-catalog-builder MANIFEST [IGNORE_PATTERN...]"
      exitWith (ExitFailure 2)

parseManifest :: [String] -> IO [Package]
parseManifest = mapM parseLine . filter (not . null)
  where
    parseLine line =
      case splitOn '\t' line of
        [name, desc, mainProgram, binDir] ->
          pure (Package name desc mainProgram binDir)
        _ -> do
          hPutStrLn stderr "tool-of-the-day: malformed manifest line"
          exitWith (ExitFailure 1)

buildCatalog :: [String] -> [Package] -> IO [(Package, [String])]
buildCatalog ignorePatterns = go Set.empty
  where
    go _ [] = pure []
    go seen (pkg : rest) = do
      (seen', bins) <- collectBins ignorePatterns seen pkg
      entries <- go seen' rest
      pure $ if null bins then entries else (pkg, bins) : entries

collectBins :: [String] -> Set.Set String -> Package -> IO (Set.Set String, [String])
collectBins ignorePatterns seen pkg = do
  exists <- doesDirectoryExist (pkgBinDir pkg)
  if not exists
    then pure (seen, [])
    else do
      names <- listDirectory (pkgBinDir pkg)
      executables <- filterM (isExecutableFile . (pkgBinDir pkg </>)) (sort (filter visibleName names))
      let mainProgram = pkgMain pkg
          ordered =
            (if not (null mainProgram) && mainProgram `elem` executables then [mainProgram] else [])
              ++ filter (/= mainProgram) executables
      pure (addBins ignorePatterns seen ordered)
  where
    visibleName ('.' : _) = False
    visibleName _ = True

isExecutableFile :: FilePath -> IO Bool
isExecutableFile path = do
  isFile <- doesFileExist path
  if not isFile
    then pure False
    else fileAccess path False False True

addBins :: [String] -> Set.Set String -> [String] -> (Set.Set String, [String])
addBins ignorePatterns seen0 bins =
  let (seen', reversed) = foldl step (seen0, []) bins
  in (seen', reverse reversed)
  where
    step (seen, acc) name
      | any (`globMatch` name) ignorePatterns = (seen, acc)
      | Set.member name seen = (seen, acc)
      | otherwise = (Set.insert name seen, name : acc)

renderEntry :: (Package, [String]) -> String
renderEntry (pkg, bins) =
  intercalate "\t" (pkgName pkg : pkgDesc pkg : bins)

globMatch :: String -> String -> Bool
globMatch [] [] = True
globMatch [] _ = False
globMatch ('*' : patternRest) text =
  globMatch patternRest text
    || case text of
      (_ : textRest) -> globMatch ('*' : patternRest) textRest
      [] -> False
globMatch ('?' : patternRest) (_ : textRest) = globMatch patternRest textRest
globMatch (patternChar : patternRest) (textChar : textRest) =
  patternChar == textChar && globMatch patternRest textRest
globMatch _ _ = False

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
