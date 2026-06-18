{-# LANGUAGE OverloadedStrings #-}

module Main where

import Control.Concurrent (forkIO, newMVar)
import Control.Concurrent.MVar (MVar, putMVar, takeMVar)
import Control.Concurrent.STM (TQueue, atomically, isEmptyTQueue, peekTQueue, readTQueue, writeTQueue)
import Control.Concurrent.STM.TQueue (newTQueue)
import Control.Monad (forM_, forever, when)
import Control.Monad.STM (STM, retry)
import Data.Aeson (FromJSON, decode, encode, object, parseJSON, withObject, (.:), (.=))
import Data.ByteString.Lazy qualified as BL
import Data.List
import Data.List.Split (chunksOf, splitOn)
import Data.Text (Text)
import Data.Text.Encoding qualified as TE
import Network.WebSockets qualified as WS
import System.Directory
import System.Directory.Internal.Prelude (unless)
import System.Environment
import Text.Read (readMaybe)
import Text.Regex.TDFA ((=~))

data Options = Options
  { oPath :: String,
    oBufferSize :: Int,
    oIP :: String,
    oPort :: Int
  }

data Chunk = Chunk
  { cRows :: String,
    cId :: Integer
  }

helpMessage :: String
helpMessage = l0 ++ "\n" ++ l1 ++ "\n" ++ l2
  where
    l0 = "Streams G-Code over a websocket to a connected printer"
    l1 = "Required Arguments: FilePath, BufferSize, IP, Port"
    l2 = "Example Usage: g-code-streamer file.gcode 100 10.0.0.210 3000"

parseArgs :: [String] -> Either String Options
parseArgs ["--help"] = Left helpMessage
parseArgs [] = Left helpMessage
parseArgs [path, buffer, ip, port] = Options <$> valPath path <*> valBuffer buffer <*> valIp ip <*> valPort port
parseArgs _ = Left helpMessage

valPath :: String -> Either String String
valPath [] = Left "No file path provided"
valPath p = if isGCode then Right p else Left "File path has to end in .gcode"
  where
    isGCode = ".gcode" `isSuffixOf` p

valBuffer :: String -> Either String Int
valBuffer b = case readMaybe b of
  Nothing -> Left $ "Buffer size '" ++ b ++ "' is not a valid number"
  Just n -> Right n

valIp :: String -> Either String String
valIp ip =
  let regex = "^[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}$" :: String
      isValid = ip =~ regex :: Bool
   in if isValid
        then Right ip
        else Left $ "Invalid IP address format: " ++ ip

valPort :: String -> Either String Int
valPort p = case readMaybe p of
  Nothing -> Left $ "Port '" ++ p ++ "' is not a valid number"
  Just n -> Right n

run :: Options -> IO ()
run o = do
  fileContent <- readFile $ oPath o
  let rows = splitOn "\n" fileContent
      batches = splitRows rows $ oBufferSize o
      chunks = generateChunks batches
  if null chunks
    then putStrLn "Error: No G-Code chunks could be generated from this file."
    else do
      putStrLn $ "Connecting to printer at " ++ oIP o ++ ":" ++ show (oPort o) ++ "..."
      WS.runClient (oIP o) (oPort o) "/websocket" (clientApp chunks)

splitRows :: [String] -> Int -> [[String]]
splitRows [] _ = []
splitRows rows buffer = chunksOf b rows
  where
    b = max 1 $ div buffer 2

generateChunks :: [[String]] -> [Chunk]
generateChunks chunks =
  map
    ( \(id', rows) ->
        Chunk
          { cRows = intercalate "\n" $ rows ++ ["M400"],
            cId = id'
          }
    )
    enumeratedRows
  where
    enumeratedRows = zip [1 ..] chunks

clientApp :: [Chunk] -> WS.ClientApp ()
clientApp chunks conn = do
  case uncons chunks of
    Nothing -> putStrLn "No chunks to send!"
    Just (chunkHead, chunkTail) -> do
      readyToSend <- newMVar True :: IO (MVar Bool)
      idQueue <- atomically (newTQueue :: STM (TQueue Integer))

      -- Listener Thread
      _ <- forkIO $ forever $ do
        msg <- (WS.receiveData conn :: IO Text)
        case parseResponse msg of
          Nothing -> return ()
          Just response -> do
            id' <- atomically $ peekTQueue idQueue
            when (id' == rId response) $ do
              putStrLn $ "Buffer with ID: " ++ show id' ++ " was processed successfully."
              _ <- atomically $ readTQueue idQueue
              putMVar readyToSend True

      -- sent first half then start sending more directly
      WS.sendTextData conn (chunkToJSON chunkHead)
      _ <- atomically $ writeTQueue idQueue $ cId chunkHead

      -- Sender Thread (Main)
      forM_ chunkTail $ \chunk -> do
        putStrLn "Waiting for server confirmation..."
        _ <- takeMVar readyToSend
        putStrLn $ "Sending chunk: " ++ show (cId chunk)
        WS.sendTextData conn (chunkToJSON chunk)
        _ <- atomically $ writeTQueue idQueue $ cId chunk
        return ()
      putStrLn "All chunks transmitted. Waiting for printer queue to empty..."
      atomically $ do
        isEmpty <- isEmptyTQueue idQueue
        unless isEmpty retry

chunkToJSON :: Chunk -> Text
chunkToJSON chunk = TE.decodeUtf8 (BL.toStrict encoded)
  where
    payload =
      object
        [ "jsonrpc" .= ("2.0" :: Text),
          "method" .= ("printer.gcode.script" :: Text),
          "params" .= object ["script" .= cRows chunk],
          "id" .= cId chunk
        ]
    encoded = encode payload

data PrinterResponse = PrinterResponse
  { rId :: Integer,
    rResult :: Maybe Text
  }
  deriving (Show)

instance FromJSON PrinterResponse where
  parseJSON = withObject "PrinterResponse" $ \v ->
    PrinterResponse
      <$> v .: "id"
      <*> v .: "result"

parseResponse :: Text -> Maybe PrinterResponse
parseResponse msg = decode (BL.fromStrict $ TE.encodeUtf8 msg)

main :: IO ()
main = do
  args <- getArgs
  let result = parseArgs args
  case result of
    Left err -> putStrLn err
    Right options -> do
      exists <- doesFileExist $ oPath options
      if exists
        then run options
        else putStrLn $ "G-Code file (" ++ oPath options ++ ") not found"
