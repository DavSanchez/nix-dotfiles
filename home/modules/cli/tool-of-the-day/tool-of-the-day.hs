module Main (main) where

import Control.Exception (IOException, try)
import Control.Monad (unless, when)
import qualified Data.ByteString as BS
import Data.Char (isSpace)
import Data.List (dropWhileEnd, isSuffixOf)
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Text.Encoding.Error (lenientDecode)
import System.Directory
  ( createDirectoryIfMissing
  , doesFileExist
  , findExecutable
  , getHomeDirectory
  , removeFile
  )
import System.Environment (getArgs, lookupEnv)
import System.Exit (ExitCode (ExitFailure, ExitSuccess), exitSuccess, exitWith)
import System.FilePath ((</>), takeFileName)
import System.IO
  ( Handle
  , IOMode (AppendMode, ReadMode)
  , hIsTerminalDevice
  , hPutStr
  , hPutStrLn
  , hSetEncoding
  , stderr
  , stdout
  , utf8
  , withBinaryFile
  , withFile
  )
import System.Posix.Process (getParentProcessID)
import System.Process (rawSystem, readProcessWithExitCode)

catalogPath :: FilePath
catalogPath = "__TOOL_OF_THE_DAY_CATALOG__"

data Package = Package
  { pkgName :: String
  , pkgDesc :: String
  , pkgBins :: [String]
  }

main :: IO ()
main = do
  hSetEncoding stdout utf8
  hSetEncoding stderr utf8
  args <- getArgs
  case args of
    [] -> runNudge False
    ["--on-shell-start"] -> runNudge True
    ["--all"] -> listAll
    ["--seen"] -> listSeen
    ["--reset"] -> resetCycle
    ["--explain"] -> explain Nothing
    ["--explain", command] -> explain (Just command)
    ["--help"] -> usage stdout
    ["-h"] -> usage stdout
    _ -> do
      hPutStrLn stderr ("tool-of-the-day: unknown option: " ++ unwords args)
      usage stderr
      exitWith (ExitFailure 2)

usage :: Handle -> IO ()
usage handle = hPutStr handle $ unlines
  [ "Usage: tool-of-the-day [OPTION]"
  , ""
  , "Print one tool declared in your Home Manager configuration, chosen without"
  , "repeats until every tool has had a turn. Also runs automatically in fresh"
  , "interactive shells (skipped in nested shells)."
  , ""
  , "  (no option)       Print the next suggested tool"
  , "  --on-shell-start  Same, but stay silent in nested shells and non-TTYs"
  , "  --all             List every tool in the catalog"
  , "  --seen            List tools already shown in the current cycle"
  , "  --reset           Clear the current cycle"
  , "  --explain [COMMAND]"
  , "                    Show tldr for COMMAND (default: last suggestion),"
  , "                    falling back to COMMAND --help"
  , "  -h, --help        Show this help"
  , ""
  , "Expand a suggestion with:  tldr <command>   or   <command> --help"
  , "State: $XDG_STATE_HOME/tool-of-the-day (or ~/.local/state/tool-of-the-day)"
  ]

runNudge :: Bool -> IO ()
runNudge onShellStart = do
  when onShellStart $ do
    tty <- hIsTerminalDevice stdout
    unless tty exitSuccess
    nested <- isNestedShell
    when nested exitSuccess

  catalog <- readCatalog
  when (null catalog) $
    if onShellStart
      then exitSuccess
      else do
        hPutStrLn stderr "tool-of-the-day: catalog is empty"
        exitWith (ExitFailure 1)

  dir <- stateDir
  createDirectoryIfMissing True dir
  let seenFile = dir </> "seen"

  (pkg, bin) <- selectNext seenFile catalog
  appendSeen seenFile (pkgName pkg) bin
  printSuggestion pkg bin

printSuggestion :: Package -> String -> IO ()
printSuggestion pkg bin =
  if bin == pkgName pkg
    then putStrLn ("💡 " ++ bin ++ " — " ++ pkgDesc pkg ++ "  ·  tldr " ++ bin)
    else
      putStrLn
        ( "💡 " ++ bin ++ " (" ++ pkgName pkg ++ ") — " ++ pkgDesc pkg
            ++ "  ·  tldr " ++ bin
        )

listAll :: IO ()
listAll = do
  catalog <- readCatalog
  mapM_
    (\pkg -> mapM_ (printEntry pkg) (pkgBins pkg))
    catalog
  where
    printEntry pkg bin =
      putStrLn (bin ++ " (" ++ pkgName pkg ++ ") — " ++ pkgDesc pkg)

listSeen :: IO ()
listSeen = do
  dir <- stateDir
  let seenFile = dir </> "seen"
  exists <- doesFileExist seenFile
  content <- if exists then readFileUtf8 seenFile else pure ""
  let entries = concatMap parseSeenLine (lines content)
  if null entries
    then putStrLn "No tools seen yet in this cycle."
    else mapM_ (\(pkg, bin) -> putStrLn (bin ++ " (" ++ pkg ++ ")")) entries

resetCycle :: IO ()
resetCycle = do
  dir <- stateDir
  removeIfExists (dir </> "seen")
  putStrLn "Cleared the tool-of-the-day cycle."

explain :: Maybe String -> IO ()
explain maybeCommand = do
  command <- case maybeCommand of
    Just name -> pure name
    Nothing -> do
      dir <- stateDir
      let seenFile = dir </> "seen"
      exists <- doesFileExist seenFile
      content <- if exists then readFileUtf8 seenFile else pure ""
      case lastMaybe (concatMap parseSeenLine (lines content)) of
        Just (_, bin) -> pure bin
        Nothing -> do
          hPutStrLn stderr "tool-of-the-day: no suggestion yet; pass a command to --explain"
          exitWith (ExitFailure 1)

  tldrPath <- findExecutable "tldr"
  tldrResult <- case tldrPath of
    Nothing -> pure Nothing
    Just path -> fmap Just (try (rawSystem path [command]) :: IO (Either IOException ExitCode))

  case tldrResult of
    Just (Right ExitSuccess) -> exitSuccess
    _ -> runHelp command

runHelp :: String -> IO ()
runHelp command = do
  result <- try (rawSystem command ["--help"]) :: IO (Either IOException ExitCode)
  case result of
    Left _ -> do
      hPutStrLn stderr ("tool-of-the-day: cannot run " ++ command ++ " --help")
      exitWith (ExitFailure 1)
    Right ExitSuccess -> exitSuccess
    Right code -> exitWith code

lastMaybe :: [a] -> Maybe a
lastMaybe = foldl (\_ item -> Just item) Nothing

stateDir :: IO FilePath
stateDir = do
  xdg <- lookupEnv "XDG_STATE_HOME"
  case xdg of
    Just dir | not (null dir) -> pure (dir </> "tool-of-the-day")
    _ -> do
      homeEnv <- lookupEnv "HOME"
      home <- case homeEnv of
        Just dir | not (null dir) -> pure dir
        _ -> getHomeDirectory
      pure (home </> ".local" </> "state" </> "tool-of-the-day")

readCatalog :: IO [Package]
readCatalog = do
  exists <- doesFileExist catalogPath
  if not exists
    then pure []
    else do
      content <- readFileUtf8 catalogPath
      pure (concatMap parseCatalogLine (lines content))

parseCatalogLine :: String -> [Package]
parseCatalogLine line =
  case splitOn '\t' line of
    (name : desc : bins@(_ : _)) -> [Package name desc bins]
    _ -> []

parseSeenLine :: String -> [(String, String)]
parseSeenLine line =
  case splitOn '\t' line of
    (pkg : bin : _) -> [(pkg, bin)]
    _ -> []

readSeen :: FilePath -> IO (Set.Set (String, String))
readSeen path = do
  exists <- doesFileExist path
  if not exists
    then pure Set.empty
    else do
      content <- readFileUtf8 path
      pure (Set.fromList (concatMap parseSeenLine (lines content)))

appendSeen :: FilePath -> String -> String -> IO ()
appendSeen path pkg bin =
  withFile path AppendMode $ \handle -> do
    hSetEncoding handle utf8
    hPutStrLn handle (pkg ++ "\t" ++ bin)

eligibleFor :: Set.Set (String, String) -> [Package] -> [(Package, String)]
eligibleFor seen = concatMap pick
  where
    pick pkg =
      [ (pkg, bin)
      | bin <- pkgBins pkg
      , not (Set.member (pkgName pkg, bin) seen)
      ]

selectNext :: FilePath -> [Package] -> IO (Package, String)
selectNext seenFile catalog = do
  seen <- readSeen seenFile
  case eligibleFor seen catalog of
    [] -> do
      removeIfExists seenFile
      selectNext seenFile catalog
    (firstEligible : restEligible) -> do
      index <- randomIndex (1 + length restEligible)
      pure (atIndex index firstEligible restEligible)
  where
    atIndex :: Int -> a -> [a] -> a
    atIndex 0 current _ = current
    atIndex _ current [] = current
    atIndex count _ (next : rest) = atIndex (count - 1) next rest

randomIndex :: Int -> IO Int
randomIndex count
  | count <= 1 = pure 0
  | otherwise = do
      result <- try (withBinaryFile "/dev/urandom" ReadMode (\handle -> BS.hGet handle 8)) :: IO (Either IOException BS.ByteString)
      case result of
        Right bytes | BS.length bytes == 8 -> do
          let value = BS.foldl' (\acc byte -> acc * 256 + fromIntegral byte) (0 :: Integer) bytes
          pure (fromIntegral (value `mod` toInteger count))
        _ -> pure 0

isNestedShell :: IO Bool
isNestedShell = do
  shellPid <- getParentProcessID
  ppidOut <- runPs ["-o", "ppid=", "-p", show shellPid]
  case ppidOut >>= parsePid of
    Just grandPid | grandPid > 1 -> do
      commOut <- runPs ["-o", "comm=", "-p", show grandPid]
      pure $ case commOut of
        Just output -> normalizeShellName output `Set.member` shellNames
        Nothing -> False
    _ -> pure False
  where
    runPs :: [String] -> IO (Maybe String)
    runPs args = do
      result <- try (readProcessWithExitCode "ps" args "") :: IO (Either IOException (ExitCode, String, String))
      pure $ case result of
        Right (ExitSuccess, output, _) -> Just output
        _ -> Nothing

    parsePid :: String -> Maybe Integer
    parsePid raw = case reads (trim raw) of
      [(pid, "")] -> Just pid
      _ -> Nothing

    normalizeShellName :: String -> String
    normalizeShellName = stripWrapper . stripLogin . takeFileName . trim

shellNames :: Set.Set String
shellNames =
  Set.fromList
    [ "zsh"
    , "fish"
    , "nu"
    , "bash"
    , "sh"
    , "dash"
    , "ksh"
    , "mksh"
    , "tcsh"
    , "csh"
    , "pwsh"
    , "elvish"
    , "xonsh"
    , "osh"
    , "ysh"
    ]

stripLogin :: String -> String
stripLogin ('-' : rest) = rest
stripLogin name = name

stripWrapper :: String -> String
stripWrapper ('.' : name)
  | "-wrapped" `isSuffixOf` name = take (length name - length "-wrapped") name
stripWrapper name = name

trim :: String -> String
trim = dropWhile isSpace . dropWhileEnd isSpace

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

removeIfExists :: FilePath -> IO ()
removeIfExists path = do
  exists <- doesFileExist path
  when exists (removeFile path)
