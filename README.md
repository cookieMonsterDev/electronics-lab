# Equuleus

Equuleus is a Phoenix/LiveView research assistant for tracking public
companies. Add a ticker, and it pulls the company's profile, filings, and
XBRL financial facts from SEC EDGAR; filings and any reading material you
upload (PDFs, articles, URLs) are chunked and embedded into a local RAG
knowledge base. A tool-using chat agent (backed by Anthropic, OpenAI,
Google Gemini, or a local Ollama model) answers questions against that
knowledge base, citing the filings and materials it drew from.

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
* [Ollama](https://ollama.com), if you want to chat with a local model, and
  for embeddings by default. Ollama is the default embedding backend
  regardless of chat backend; it can be switched to OpenAI or Gemini in the
  Settings screen (Anthropic has no embeddings endpoint, so it can't embed).
  With the defaults, pull:

  ```sh
  ollama pull qwen3
  ollama pull nomic-embed-text
  ```

No separate database service is required — data is stored in a local
SQLite file, with `sqlite-vec` for vector search:

* `:dev`/`:prod`: the path recorded in a bootstrap file,
  `bootstrap.json`, in the OS user-data directory
  (`Equuleus.Paths.data_dir/0`: `~/Library/Application Support/Equuleus`
  on macOS, `%APPDATA%\Equuleus` on Windows, `~/.local/share/equuleus` on
  Linux). It is created on first run with `database_path` (default
  `equuleus.db` in that directory) and a generated `secret_key_base`, which
  signs session cookies and derives the key that encrypts API keys saved in
  Settings — keep it alongside the database. Set `DATABASE_PATH` to use a
  different file (e.g. `DATABASE_PATH=./equuleus_dev.db` for a repo-local
  dev database).
* `:test`: `equuleus_test.db` in the repo root.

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

Optional launchers (load `.env` if present, then run `mix phx.server`):

* `priv/scripts/run` — macOS / Linux
* `priv/scripts/run.bat` — Windows

`priv/icon.ico` is for shortcuts / a future Windows installer. On macOS,
`priv/scripts/rebuild_app_icon.sh` regenerates `priv/icon.png` and the app
bundle's `.icns` from `priv/icon.svg` (needs `npx`, plus macOS-only `sips`
and `iconutil`).

## Environment variables

Copy `.env.example` to `.env` and fill in the values below, then
`set -a && source .env && set +a` before starting the server (or use
[direnv](https://direnv.net/) to do this automatically per-directory).

**Precedence:** values saved from the onboarding or Settings screens
(API keys, models, base URLs, user agents, the active chat and embedding
backends) are stored in the database's `settings` table and take precedence
over environment variables and `config/*.exs` (`Equuleus.Config` checks
`Equuleus.Settings` first). Once a value has been saved there, changing the
matching env var has no effect — change it in Settings instead.

| Variable | Purpose | Default |
|---|---|---|
| `EQUULEUS_UI_MODE` | Set to `web` to force the plain browser-served endpoint instead of the native desktop window (`:dev`/`:prod` only — `:test` is always `web`, no override) | `desktop` |
| `NO_WX` | `1` or `true` also forces `web` mode | unset |
| `PHX_SERVER` | `web` mode only: start the endpoint (set automatically by `mix phx.server`; needed for releases) | unset |
| `PORT` | `web` mode only: HTTP port | `4000` |
| `PHX_HOST` | `:prod` `web` mode only: public host used in generated URLs | `example.com` |
| `EDGAR_USER_AGENT` | User-Agent sent to SEC EDGAR, per its [fair-access policy](https://www.sec.gov/os/webmaster-faq#developers) — should identify your app and a real contact | placeholder, set this before syncing companies |
| `SCRAPER_USER_AGENT` | User-Agent sent when fetching reading-material URLs | placeholder |
| `ANTHROPIC_API_KEY` | Enables the Anthropic chat backend | unset (Anthropic calls fail without it) |
| `ANTHROPIC_CHAT_MODEL` | Anthropic chat model | `claude-opus-4-8` |
| `OPENAI_API_KEY` | Enables the OpenAI chat/embedding backend | unset |
| `OPENAI_CHAT_MODEL` | OpenAI chat model | `gpt-4.1` |
| `OPENAI_EMBED_MODEL` | OpenAI embedding model | `text-embedding-3-small` |
| `GEMINI_API_KEY` | Enables the Google Gemini chat/embedding backend | unset |
| `GEMINI_CHAT_MODEL` | Gemini chat model | `gemini-3.5-flash` |
| `GEMINI_EMBED_MODEL` | Gemini embedding model | `gemini-embedding-001` |
| `OLLAMA_BASE_URL` | Ollama server address | `http://localhost:11434` |
| `OLLAMA_CHAT_MODEL` | Local chat model | `qwen3` |
| `OLLAMA_EMBED_MODEL` | Local embedding model | `nomic-embed-text` |
| `DATABASE_PATH` | `:dev`/`:prod` override for the SQLite file path (otherwise taken from the bootstrap file, see Prerequisites) | bootstrap `database_path` |
| `POOL_SIZE` | `:dev`/`:prod` database connection pool size | `8` |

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
  `embed/2`, `encode_messages/1`, `encode_tools/1`) with `Anthropic`, `OpenAI`, `Gemini`, and `Ollama`
  implementations. The chat backend is picked per conversation; embeddings
  use one configured backend (Ollama by default; OpenAI or Gemini via
  Settings).
* **`Equuleus.Workers`** — Oban jobs: `CompanySync` (EDGAR profile/filings/
  facts ingestion), `MaterialIngest` (extract/chunk/embed), `EmbedChunk`
  (batch re-embedding of existing chunks after the embedding dimension
  changes, e.g. when switching embedding backend), and
  `RefreshTickerCache` (weekly, mirrors SEC's own ticker file rebuild).
  Queues are capped low (`sync: 2, ingest: 2, embed: 2`) since
  SQLite only supports one writer at a time.
* **`Equuleus.Settings`** / **`Equuleus.Config`** — DB-backed key/value
  settings (secrets encrypted via `Equuleus.Vault`), checked ahead of
  `Application` config; `Config` is the single read path for provider
  configuration.
* **`Equuleus.Paths`** / **`Equuleus.Bootstrap`** / **`Equuleus.Database`**
  — OS user-data locations, the bootstrap file (database path +
  `secret_key_base`), and validating/switching the active SQLite file.
* **`Equuleus.DataSource`** / **`Equuleus.DataSources`** — behaviour and
  registry for company data sources (SEC EDGAR today).
* **`Equuleus.Scraper`** — fetches URLs (respecting `robots.txt`) and
  extracts article text for material ingestion.
* **`Equuleus.Desktop.Dialog`** — native file/directory pickers in desktop
  mode.
* **`Equuleus.Evals`** — grounding/tool-use eval harness against a real
  backend (`mix equuleus.eval`).

Data flow, end to end: add a company → `CompanySync` fetches its EDGAR
profile, filings, and financial facts → filing documents are ingested into
`RAG` alongside any materials you add → the chat agent's tools query
`Companies`, `Financials`, and `RAG` to answer questions, citing sources.

## Tests

Deterministic suite (no Ollama or API keys required):

```sh
mix test
# check-only gate used in CI (compile warnings, lockfile, formatting, tests):
mix ci
# local variant that also formats and prunes mix.lock in place:
mix precommit
```

Tests tagged `:live` call real services (e.g. a local Ollama with
`nomic-embed-text` and `qwen3:8b` pulled) and are excluded by default:

```sh
mix test --include live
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
# Note: OLLAMA_CHAT_MODEL only applies if no Ollama chat model has been saved
# in Settings/onboarding — a saved value takes precedence over env vars.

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
