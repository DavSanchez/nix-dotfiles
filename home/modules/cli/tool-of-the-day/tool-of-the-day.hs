{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Exception (IOException, catch, throwIO, try)
import Control.Monad (unless, when)
import Data.Bits (shiftL, (.|.))
import qualified Data.ByteString as BS
import Data.List (isPrefixOf, unsnoc)
import Data.List.NonEmpty (NonEmpty ((:|)), nonEmpty)
import qualified Data.List.NonEmpty as NE
import Data.Maybe (fromMaybe, mapMaybe)
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import qualified Data.Text.IO as TIO
import qualified Data.Text.Read as TR
import Data.Word (Word64)
import System.Directory
  ( XdgDirectory (XdgState),
    createDirectoryIfMissing,
    findExecutable,
    getXdgDirectory,
    removeFile,
  )
import System.Environment (getArgs, lookupEnv)
import System.Exit (ExitCode (ExitFailure, ExitSuccess), exitSuccess, exitWith)
import System.FilePath (takeFileName, (</>))
import System.IO
  ( Handle,
    IOMode (AppendMode, ReadMode, WriteMode),
    hIsTerminalDevice,
    hPutStr,
    hPutStrLn,
    hSetEncoding,
    stderr,
    stdout,
    utf8,
    withBinaryFile,
    withFile,
  )
import System.IO.Error (isDoesNotExistError)
import System.Posix.Process (getParentProcessID)
import System.Process (rawSystem, readProcessWithExitCode)

data Package = Package
  { pkgName :: !T.Text,
    pkgDesc :: !T.Text,
    pkgBins :: !(NonEmpty T.Text)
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
    ["--explain", command]
      | not (null command),
        not ("-" `isPrefixOf` command) ->
          explain (Just (T.pack command))
    ["--help"] -> usage stdout
    ["-h"] -> usage stdout
    _ -> do
      hPutStrLn stderr ("tool-of-the-day: unknown option: " ++ unwords args)
      usage stderr
      exitWith (ExitFailure 2)

usage :: Handle -> IO ()
usage handle =
  hPutStr handle $
    unlines
      [ "Usage: tool-of-the-day [OPTION]",
        "",
        "Print one tool declared in your Home Manager configuration, chosen without",
        "repeats until every tool has had a turn. Also runs automatically in fresh",
        "interactive shells (skipped in nested shells).",
        "",
        "  (no option)       Print the next suggested tool",
        "  --on-shell-start  Same, but stay silent in nested shells and non-TTYs",
        "  --all             List every tool in the catalog",
        "  --seen            List tools already shown in the current cycle",
        "  --reset           Clear the current cycle",
        "  --explain [COMMAND]",
        "                    Show tldr for COMMAND (default: last suggestion),",
        "                    falling back to COMMAND --help",
        "  -h, --help        Show this help",
        "",
        "Expand a suggestion with:  tldr <command>   or   <command> --help",
        "State: $XDG_STATE_HOME/tool-of-the-day (or ~/.local/state/tool-of-the-day)"
      ]

runNudge :: Bool -> IO ()
runNudge onShellStart
  | onShellStart = nudge `catch` (\(_ :: IOException) -> exitSuccess)
  | otherwise = nudge
  where
    nudge = do
      when onShellStart $ do
        tty <- hIsTerminalDevice stdout
        unless tty exitSuccess
        nested <- isNestedShell
        when nested exitSuccess

      catalog <- readCatalog
      neCatalog <- case nonEmpty catalog of
        Nothing -> emptyCatalog
        Just ne -> pure ne

      dir <- stateDir
      createDirectoryIfMissing True dir
      let seenFile = dir </> "seen"

      seen <- readSeen seenFile
      (mode, pkg, bin) <- selectNext seen neCatalog
      recordSeen mode seenFile (pkgName pkg) bin
      printSuggestion pkg bin

    emptyCatalog
      | onShellStart = exitSuccess
      | otherwise = do
          hPutStrLn stderr "tool-of-the-day: catalog is empty"
          exitWith (ExitFailure 1)

printSuggestion :: Package -> T.Text -> IO ()
printSuggestion pkg bin = do
  color <- shouldColorize
  let paint = style color
      label
        | bin == pkgName pkg = paint "1;32" bin
        | otherwise = paint "1;32" bin <> paint "2" (" (" <> pkgName pkg <> ")")
  TIO.putStrLn (paint "1;33" "💡 Tool of the day:")
  TIO.putStrLn
    ( "  "
        <> label
        <> paint "2" " — "
        <> pkgDesc pkg
        <> paint "2" "  ·  "
        <> paint "36" ("tldr " <> bin)
    )

shouldColorize :: IO Bool
shouldColorize = do
  tty <- hIsTerminalDevice stdout
  noColor <- lookupEnv "NO_COLOR"
  term <- lookupEnv "TERM"
  pure (tty && maybe True null noColor && maybe True (/= "dumb") term)

style :: Bool -> T.Text -> T.Text -> T.Text
style enabled code text
  | enabled = "\ESC[" <> code <> "m" <> text <> "\ESC[0m"
  | otherwise = text

listAll :: IO ()
listAll = do
  catalog <- readCatalog
  mapM_
    (\pkg -> mapM_ (printEntry pkg) (pkgBins pkg))
    catalog
  where
    printEntry pkg bin =
      TIO.putStrLn (bin <> " (" <> pkgName pkg <> ") — " <> pkgDesc pkg)

listSeen :: IO ()
listSeen = do
  dir <- stateDir
  entries <- readSeenEntries (dir </> "seen")
  if null entries
    then TIO.putStrLn "No tools seen yet in this cycle."
    else mapM_ (\(pkg, bin) -> TIO.putStrLn (bin <> " (" <> pkg <> ")")) entries

resetCycle :: IO ()
resetCycle = do
  dir <- stateDir
  removeIfExists (dir </> "seen")
  TIO.putStrLn "Cleared the tool-of-the-day cycle."

explain :: Maybe T.Text -> IO ()
explain maybeCommand = do
  commandText <- case maybeCommand of
    Just name -> pure name
    Nothing -> do
      dir <- stateDir
      entries <- readSeenEntries (dir </> "seen")
      case snd <$> unsnoc entries of
        Just (_, bin) -> pure bin
        Nothing -> do
          hPutStrLn stderr "tool-of-the-day: no suggestion yet; pass a command to --explain"
          exitWith (ExitFailure 1)

  let command = T.unpack commandText
  tldrPath <- findExecutable "tldr"
  tldrResult <- case tldrPath of
    Nothing -> pure Nothing
    Just path -> fmap Just (try (rawSystem path ["--", command]) :: IO (Either IOException ExitCode))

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

stateDir :: IO FilePath
stateDir = getXdgDirectory XdgState "tool-of-the-day"

readCatalog :: IO [Package]
readCatalog = do
  maybePath <- lookupEnv "TOOL_OF_THE_DAY_CATALOG"
  case maybePath of
    Just path | not (null path) -> do
      content <- readFileUtf8IfExists path
      pure (mapMaybe parseCatalogLine (T.lines content))
    _ -> pure []

parseCatalogLine :: T.Text -> Maybe Package
parseCatalogLine line =
  case T.split (== '\t') line of
    (name : desc : rawBins)
      | not (T.null name) ->
          Package name desc <$> nonEmpty (filter (not . T.null) rawBins)
    _ -> Nothing

parseSeenLine :: T.Text -> Maybe (T.Text, T.Text)
parseSeenLine line =
  case T.split (== '\t') line of
    [pkg, bin] | not (T.null pkg), not (T.null bin) -> Just (pkg, bin)
    _ -> Nothing

readSeenEntries :: FilePath -> IO [(T.Text, T.Text)]
readSeenEntries path = do
  content <- readFileUtf8IfExists path
  pure (mapMaybe parseSeenLine (T.lines content))

readSeen :: FilePath -> IO (Set.Set (T.Text, T.Text))
readSeen path = Set.fromList <$> readSeenEntries path

recordSeen :: IOMode -> FilePath -> T.Text -> T.Text -> IO ()
recordSeen mode path pkg bin =
  withFile path mode $ \handle -> do
    hSetEncoding handle utf8
    TIO.hPutStrLn handle (pkg <> "\t" <> bin)

allCandidates :: NonEmpty Package -> NonEmpty (Package, T.Text)
allCandidates catalog = catalog >>= \pkg -> (pkg,) <$> pkgBins pkg

selectNext :: Set.Set (T.Text, T.Text) -> NonEmpty Package -> IO (IOMode, Package, T.Text)
selectNext seen catalog =
  case NE.filter isUnseen candidates of
    (firstEligible : restEligible) ->
      pick AppendMode (firstEligible :| restEligible)
    [] ->
      pick WriteMode candidates
  where
    candidates = allCandidates catalog
    isUnseen (pkg, bin) = Set.notMember (pkgName pkg, bin) seen

    pick mode (firstEligible :| restEligible) = do
      index <- randomIndex (1 + length restEligible)
      let (pkg, bin) = atIndex index firstEligible restEligible
      pure (mode, pkg, bin)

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
          let value = BS.foldl' (\acc byte -> (acc `shiftL` 8) .|. fromIntegral byte) (0 :: Word64) bytes
          pure (fromIntegral (value `rem` fromIntegral count))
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
    parsePid raw = case TR.decimal (T.strip (T.pack raw)) of
      Right (pid, rest) | T.null rest -> Just pid
      _ -> Nothing

    normalizeShellName :: String -> T.Text
    normalizeShellName =
      stripWrapper . stripLogin . T.pack . takeFileName . T.unpack . T.strip . T.pack

shellNames :: Set.Set T.Text
shellNames =
  Set.fromList
    [ "zsh",
      "fish",
      "nu",
      "bash",
      "sh",
      "dash",
      "ksh",
      "mksh",
      "tcsh",
      "csh",
      "pwsh",
      "elvish",
      "xonsh",
      "osh",
      "ysh"
    ]

stripLogin :: T.Text -> T.Text
stripLogin name = fromMaybe name (T.stripPrefix "-" name)

stripWrapper :: T.Text -> T.Text
stripWrapper name = fromMaybe name (T.stripPrefix "." name >>= T.stripSuffix "-wrapped")

readFileUtf8IfExists :: FilePath -> IO T.Text
readFileUtf8IfExists path =
  (TE.decodeUtf8Lenient <$> BS.readFile path) `catch` \err ->
    if isDoesNotExistError err then pure T.empty else throwIO err

removeIfExists :: FilePath -> IO ()
removeIfExists path =
  removeFile path `catch` \err ->
    unless (isDoesNotExistError err) (throwIO err)
