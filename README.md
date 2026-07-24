# Equuleus

Equuleus is a Phoenix/LiveView research assistant for tracking public
companies. Add a ticker, and it pulls the company's profile, filings, and
XBRL financial facts from SEC EDGAR; filings and any reading material you
upload (PDFs, articles, URLs) are chunked and embedded into a local RAG
knowledge base. A tool-using chat agent (backed by Anthropic or a local
Ollama model) answers questions against that knowledge base, citing the
filings and materials it drew from.

## Prerequisites

* Elixir 1.17+ and a compatible Erlang/OTP
* `wxWidgets` support in that Erlang/OTP build (the `:wx` application) —
  needed by [`elixir-desktop`](https://github.com/elixir-desktop/desktop) to
  open the native window. Already satisfied by a Homebrew-installed Erlang
  on macOS; elsewhere, install `wxWidgets` first (e.g. `brew install
  wxwidgets` or `apt install libwxgtk3.2-dev` before building Erlang) or use
  an Erlang build configured `--with-wx`. No display or wx at all? Set
  `EQUULEUS_UI_MODE=web` to run as a plain browser-served app instead (this
  is forced automatically in `mix test`/CI — see
  `Equuleus.Config.ui_mode/0`).
* [`pdftotext`](https://poppler.freedesktop.org/) (part of `poppler-utils` /
  `poppler`) — required for ingesting PDF materials
  (`lib/equuleus/materials/text_extractor.ex`). Without it, PDF ingestion
  fails with an error explaining how to install it; other material types
  (`.txt`/`.md`/`.epub`/URLs) are unaffected. Install per OS:
  * macOS: `brew install poppler`
  * Debian/Ubuntu: `apt install poppler-utils`
  * Windows: no single-command install yet — grab a build from
    [oschwartz10612/poppler-windows](https://github.com/oschwartz10612/poppler-windows)
    and add its `bin/` directory to `PATH`.
* [Ollama](https://ollama.com), if you want to chat with a local model
  instead of Anthropic. Embeddings always go through Ollama regardless of
  chat backend (Anthropic has no embeddings endpoint), so it's needed either
  way for RAG. Pull the default models:

  ```sh
  ollama pull qwen3
  ollama pull nomic-embed-text
  ```

No separate database service is required — data is stored in local SQLite
files (`priv/*.db`) via `sqlite-vec` for vector search.

## Setup

```sh
mix setup      # deps.get, ecto.setup, assets.setup, assets.build
cp .env.example .env # fill in EDGAR_USER_AGENT at minimum
set -a && source .env && set +a
mix phx.server # or: iex -S mix phx.server
```

Visit [`localhost:4000`](http://localhost:4000) when running in `:web` mode
(`EQUULEUS_UI_MODE=web`). In the default `:desktop` mode a native window
opens instead.

### App icon

`Desktop.Window` loads `priv/icon.png` for the window/taskbar. That is enough
on Windows and Linux. On macOS the Dock still shows Erlang's icon when you
start via `mix`, because the process is `erl` — use the app bundle instead:

```sh
open macos/Equuleus.app
```

Optional helpers (set `WX_APP_ICON` / `WX_APP_TITLE`, then start Mix):

* `priv/scripts/run` — macOS / Linux
* `priv/scripts/run.bat` — Windows

`priv/icon.ico` is for shortcuts / a future Windows installer. Regenerate
icons with `priv/scripts/rebuild_app_icon.sh`.

## Environment variables

Copy `.env.example` to `.env` and fill in the values below, then
`set -a && source .env && set +a` before starting the server (or use
[direnv](https://direnv.net/) to do this automatically per-directory).

| Variable | Purpose | Default |
|---|---|---|
| `EQUULEUS_UI_MODE` | Set to `web` to force the plain browser-served endpoint instead of the native desktop window (`:dev`/`:prod` only — `:test` is always `web`, no override) | `desktop` |
| `ANTHROPIC_API_KEY` | Enables the Anthropic chat backend | unset (Anthropic calls fail without it) |
| `EDGAR_USER_AGENT` | User-Agent sent to SEC EDGAR, per its [fair-access policy](https://www.sec.gov/os/webmaster-faq#developers) — should identify your app and a real contact | placeholder, set this before syncing companies |
| `SCRAPER_USER_AGENT` | User-Agent sent when fetching reading-material URLs | placeholder |
| `OLLAMA_BASE_URL` | Ollama server address | `http://localhost:11434` |
| `OLLAMA_CHAT_MODEL` | Local chat model | `qwen3` |
| `OLLAMA_EMBED_MODEL` | Local embedding model | `nomic-embed-text` |
| `DATABASE_PATH` | SQLite file path (prod only) | — |
| `SECRET_KEY_BASE` | Phoenix session/cookie signing (prod only) | — |

## Architecture

* **`Equuleus.Companies`** — tracked companies, backed by SEC EDGAR lookups.
* **`Equuleus.Edgar`** — EDGAR HTTP client. All requests are serialized
  through `Equuleus.Edgar.RateLimiter` to stay within SEC's fair-access
  policy (~10 requests/second).
* **`Equuleus.Financials`** — normalizes EDGAR's XBRL `companyfacts` payload
  into stored financial facts.
* **`Equuleus.Materials`** — user-uploaded/URL-ingested reading material
  (PDF, HTML, plain text).
* **`Equuleus.RAG`** — chunking, embedding, and vector search over filings
  and materials (`sqlite-vec`).
* **`Equuleus.Chat`** — conversations, messages, and the tool-using agent
  loop (`chat/agent.ex`) that drives the LLM backends against `RAG` and
  `Companies`/`Financials` data.
* **`Equuleus.LLM`** — a `Backend` behaviour (`chat/2`, `stream_chat/4`,
  `embed/2`) with `Anthropic` and `Ollama` implementations.
* **`Equuleus.Workers`** — Oban jobs: `CompanySync` (EDGAR profile/filings/
  facts ingestion), `MaterialIngest` (extract/chunk/embed), and
  `RefreshTickerCache` (weekly, mirrors SEC's own ticker file rebuild).
  Queues are capped low (`sync: 3, ingest: 2, embed: 2`) since SQLite only
  supports one writer at a time.

Data flow, end to end: add a company → `CompanySync` fetches its EDGAR
profile, filings, and financial facts → filing documents are ingested into
`RAG` alongside any materials you add → the chat agent's tools query
`Companies`, `Financials`, and `RAG` to answer questions, citing sources.

## Tests

Deterministic suite (no Ollama required):

```sh
mix test
# or the precommit gate used in CI:
mix precommit
```

### Optional Playwright smoke (live Ollama + NVIDIA)

Browser e2e is **opt-in** and not run by CI. It expects a running app and
local Ollama:

```sh
# Terminal 1 — pull model + start app
ollama pull qwen3:8b
ollama pull nomic-embed-text
export EQUULEUS_UI_MODE=web
export OLLAMA_CHAT_MODEL=qwen3:8b
mix phx.server

# Terminal 2 — seed NVIDIA (avoids SEC ticker-cache dependency) + run smoke
bash e2e/seed_nvidia.sh
cd e2e
npm install
npm run e2e:install
npm run e2e
```

The default scenarios expect **NVIDIA (NVDA)** already tracked (use
`e2e/seed_nvidia.sh`), select the **ollama** backend, and cover:

- thinking → assistant reply with no inline error
- Chat → Companies → Chat while a reply is in flight (generation must
  survive the LiveView remount)

Set `EQUULEUS_BASE_URL` if the server is not on `http://localhost:4000`.

For non-UI agent/tool grounding against a live backend, see
`mix equuleus.eval --backend ollama`.

## License

MIT — see [LICENSE](LICENSE).
