# g-code-streamer

A command-line tool that streams a G-code file over a WebSocket to a
[Moonraker](https://moonraker.readthedocs.io/)/Klipper 3D printer. Instead of
uploading a whole file, it sends the G-code in buffered chunks and waits for the
printer to confirm each chunk before sending the next one, so the printer's
command queue does not overflow.

## How it works

1. The G-code file is read and split into batches of lines. Each batch holds
   `bufferSize / 2` lines, with a minimum of one line per batch.
2. An `M400` command (wait for all moves to finish) is appended to every batch.
   This gives the printer a clear point at which a batch is fully processed.
3. The tool opens a WebSocket connection to the printer's `/websocket` endpoint
   and sends each batch as a [JSON-RPC](https://www.jsonrpc.org/) request using
   Moonraker's `printer.gcode.script` method.
4. After sending a batch, it waits for the matching JSON-RPC response, identified
   by its request `id`, before sending the next one. This back-pressure keeps the
   printer's buffer from being overrun.
5. Once every batch has been transmitted, the tool waits for the last batch to be
   acknowledged before exiting.

## Building

This is a [Cabal](https://www.haskell.org/cabal/) project. With a Haskell
toolchain installed (GHC and Cabal, for example via
[GHCup](https://www.haskell.org/ghcup/)):

```sh
cabal build
```

## Usage

```sh
g-code-streamer <FilePath> <BufferSize> <IP> <Port>
```

| Argument     | Description                                                        |
| ------------ | ------------------------------------------------------------------ |
| `FilePath`   | Path to the G-code file. Must end in `.gcode`.                     |
| `BufferSize` | Number of lines to keep in flight. Batches are `BufferSize / 2`.   |
| `IP`         | The printer's IPv4 address (for example `10.0.0.210`).            |
| `Port`       | The WebSocket port (for example `3000`).                          |

### Example

```sh
g-code-streamer file.gcode 100 10.0.0.210 3000
```

Or, running through Cabal during development:

```sh
cabal run g-code-streamer -- file.gcode 100 10.0.0.210 3000
```

Show the help message:

```sh
g-code-streamer --help
```

## Requirements

- A printer running Moonraker that accepts JSON-RPC over a WebSocket at
  `/websocket` and supports the `printer.gcode.script` method.
- The printer must understand the `M400` G-code command.

## License

BSD-3-Clause. See [LICENSE](LICENSE).
