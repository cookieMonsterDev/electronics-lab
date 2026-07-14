# Equuleus — Desktop App Plan

_Last updated: 2026-07-14. Supersedes the previous web-oriented improvement plan. New direction: Equuleus becomes a fully local **desktop application** built with [elixir-desktop](https://github.com/elixir-desktop/desktop)._

Equuleus is a Phoenix 1.8 / LiveView financial-research assistant: it tracks companies via SEC EDGAR, ingests filings and reading materials into a local RAG knowledge base (SQLite + `sqlite-vec`), and answers questions through a tool-using chat agent (Anthropic or local Ollama).

**Target product shape:**

- A native desktop app (macOS / Windows / Linux) — a `Desktop.Window` hosting the existing LiveView UI. No server deployment, no env vars, no terminal.
- **All configuration lives in the app**: LLM providers/keys/models, SEC user agent, storage paths — set through a Settings UI and stored in SQLite. Environment variables become an optional dev-time override, never a requirement.
- **User owns their data**: the SQLite database file and all material files live on the user's PC at user-chosen paths. The app can create a fresh database or open an existing one.
- **First-run splash/onboarding**: a wizard that explains the app and walks through every required setting; can be disabled for subsequent launches and re-run on demand.
- **Generic & extensible**: LLM providers, data sources, and tools are registries behind behaviours; adding one means adding one module + one registry entry, with settings UI derived from provider metadata rather than hand-built per provider.

Effort legend: S (< half a day), M (half–2 days), L (2+ days).

---

## Phase 0 — Done ✅

Completed since the previous plan: MIT `LICENSE`, real README, fixed `docs*` gitignore (docs/ now tracked), tab titles + meta descriptions, centered/transparent nav, CI workflow (`mix precommit`). Nothing remains here.

---

## Phase 1 — Foundations ✅ Complete

Refactors that everything later depends on. No user-visible change yet. All six items landed on `master` on 2026-07-13 (see Progress Log at the end of this file).

### 1.1 Config resolution helper (S–M) — ✅ Done (`88cdc72`)

The `Application.get_env(:equuleus, __MODULE__)` + `req_options`/`base_url`/`api_key` boilerplate is copy-pasted across `llm.ex`, `edgar.ex`, `scraper.ex`, and both LLM backends. Extract `Equuleus.Config` with a single resolution order baked in:

```
DB setting (Phase 3) → Application config → compiled default
```

Until Phase 3 lands the DB layer is a no-op, so this is a pure refactor now and a drop-in later. Keep the `:req_options` test-injection path (`config/test.exs` uses `Req.Test` plugs) working through the helper.

### 1.2 `Equuleus.Paths` + bootstrap file (M) — **new, load-bearing** — ✅ Done (`f53334a`)

Settings live in SQLite, but the *database path itself* can't (chicken-and-egg). Introduce a two-tier scheme:

- **Tier 0 — OS conventions.** `Equuleus.Paths` resolves the platform user-data dir via `:filename.basedir(:user_data, "Equuleus")` (`~/Library/Application Support/Equuleus` on macOS, `%APPDATA%` on Windows, `~/.local/share/equuleus` on Linux) and provides `data_dir/0`, `default_database_path/0`, `default_materials_dir/0`, creating directories on demand.
- **Tier 1 — bootstrap file.** A tiny JSON file at `Paths.data_dir()/bootstrap.json` read *before* the Repo starts, holding only what must exist pre-DB: `database_path` and a generated-once `secret_key_base` (replaces the `SECRET_KEY_BASE` env var — it only signs local LiveView session cookies here). Missing file ⇒ first run: generate secrets, use default paths, write it.
- **Tier 2 — everything else** goes in the SQLite `settings` table (Phase 3).

Wire `application.ex`/`runtime.exs` to configure `Equuleus.Repo` from the bootstrap file in dev and prod alike (test keeps its fixed `equuleus_test.db` + sandbox). Dev may keep `./equuleus_dev.db` via an env override so the repo checkout stays self-contained.

Also introduce an **`Equuleus.Persistence` supervisor** wrapping `Repo` → `Ecto.Migrator` → `Oban` → `TickerCache` as one restartable subtree. This is what makes "switch database at runtime" (4.2) a supervisor restart instead of an app relaunch.

### 1.3 Supervise the agent and streaming tasks (M) — ✅ Done (`86cdfe4`)

`chat/agent.ex:46` runs the agent loop via bare `Task.start` (unsupervised, unlinked) — a crash mid-loop is silently lost and the UI hangs on "thinking"; both LLM backends do the same for streaming. Add `Equuleus.TaskSupervisor` to the tree, use `Task.Supervisor.start_child/2`, notify the LiveView on abnormal exit, and actually cancel the task when the 2-minute stream timeout fires.

### 1.4 Error-handling hardening (M) — ✅ Done (`86cdfe4`)

Known crash points on malformed input — all worse in a desktop app where a crash means a broken window, not a 500 page:

- `chat_live.ex`: `String.to_integer/1` on user-supplied params (`/conversations/abc` crashes) → `Integer.parse/1` + graceful fallback; same for citation markers.
- `llm.ex:24`: `Map.fetch!` on unknown backend raises → `{:error, :unknown_backend}` surfaced in UI (matters once backends are user-configurable).
- `agent.ex:165`: `[block] = message.content_blocks` crashes on multi-block messages → defensive match.
- Both backends: `Jason.decode!` on provider payloads → decode defensively at the trust boundary, map to `{:llm_stream_error, ...}`. Sweep for other bang-calls on external data.

### 1.5 Deduplicate LLM backends (M) — ✅ Done (`86cdfe4`)

`drain/1`, response handling, and stream-buffer parsing are near-identical between `anthropic.ex` and `ollama.ex` → extract shared `Equuleus.LLM.SSE`/`StreamParser` helpers. Directly lowers the cost of the OpenAI/Gemini backends (3.2). Same for the `to_date/1` + batch-insert helpers duplicated across `companies.ex`, `financials.ex`, `rag.ex`.

### 1.6 Strip server-deployment scaffolding (S) — ✅ Done (`098919c`)

The desktop pivot makes these definitively dead, not "maybe keep":

- Remove `dns_cluster` dep + `DNSCluster` child + `DNS_CLUSTER_QUERY`.
- Remove `swoosh`, `Equuleus.Mailer`, `/dev/mailbox` route.
- Gut `runtime.exs` prod block: `PHX_HOST`/SSL/`force_ssl`/`PHX_SERVER` guidance goes away; `DATABASE_PATH`/`SECRET_KEY_BASE` are replaced by 1.2. `EDGAR_USER_AGENT`, `SCRAPER_USER_AGENT`, `ANTHROPIC_API_KEY`, `OLLAMA_*` remain as optional dev overrides only (lowest precedence after Phase 3).
- Pin the loose deps while in `mix.exs`: `ecto_sqlite3` and `lazy_html` → proper `~>` constraints.

---

## Phase 2 — Desktop shell (elixir-desktop) — ✅ Complete (`1590556`)

### 2.1 Convert the app to elixir-desktop (M–L) — ✅ Done

Implemented largely as planned, with two corrections discovered during implementation:

- **Dependency**: the last *published hex release* (`desktop` 1.5.3, March 2024) fails to compile against current `phoenix_html`/`phoenix_live_view` (`Desktop.Menu.__using__` imports `sigil_e`/`sigil_E`, since removed). The package's own "Your first Desktop App" guide itself recommends the git dependency for this reason. Used `{:desktop, github: "elixir-desktop/desktop"}`, pinned to a specific commit SHA in `mix.lock` for reproducibility. Revisit once/if a newer hex release fixes this.
- `EquuleusWeb.Endpoint`: `use Desktop.Endpoint, otp_app: :equuleus` (confirmed via source: it only overrides `url/0` to substitute the real bound port when configured port is `0` — byte-identical to `Phoenix.Endpoint` behavior otherwise) plus `plug Desktop.Auth` (restricts requests to the app's own WebView, per the package's getting-started guide), gated at *runtime* per-request on `Equuleus.Config.desktop?/0` rather than compile-time, so `EQUULEUS_UI_MODE`/`NO_WX` toggling doesn't need a recompile.
- `application.ex`: `Desktop.Window` child appended conditionally (see 2.2) — `app`, `id`, `title`, `size`, `menubar` as planned; `icon` deferred (no icon asset exists yet — packaging, Phase 6); `url:` always points at `/` for now (no `/welcome` route yet — Phase 5).
- Confirmed: merely depending on `:desktop` starts its own `Desktop.Env` supervision subtree regardless of whether `Desktop.Window` is ever added — handled by 2.2's explicit `config :desktop, :backend, :browser` in `:web` mode, layered on top of the package's own `NO_WX` detection rather than replacing it.
- Migrations already ran at boot via `Equuleus.Persistence`/`Ecto.Migrator` (1.2) — no further change needed here.

### 2.2 Dual-mode: desktop and headless (S–M) — **keeps dev & CI working** — ✅ Done

`config :equuleus, :ui_mode, :desktop | :web`, resolved in `runtime.exs`: **`:test` is always forced to `:web`, unconditionally** (hard requirement — verified with a regression test, `test/equuleus/application_test.exs`, asserting no `Desktop.Window` child/process exists under `mix test`). `:dev`/`:prod` default to `:desktop`, overridable via `EQUULEUS_UI_MODE=web` or the package's own `NO_WX=1`. `Desktop.Window` is only appended to the supervision tree when `Equuleus.Config.desktop?/0` is true. Endpoint binds to loopback + OS-assigned port (`{127, 0, 0, 1}, port: 0`) in `:desktop` mode; `:web` mode keeps the existing fixed-port `mix phx.server` dev loop untouched.

### 2.3 Native menu bar (S–M) — ✅ Done (minimal)

`EquuleusWeb.MenuBar` (`Desktop.Menu`): File → Quit, Help → About (version info via `Desktop.Window.show_notification/3`). Kept intentionally thin — "New conversation" / "Open database…" / "Settings…" / "Setup guide" items from the original sketch need routes/features that don't exist yet (Settings is Phase 3, onboarding is Phase 5); revisit this menu as those land.

### 2.4 Bundle-ability of native dependencies (M) — **packaging blocker, decide early** — ✅ Done (detection helpers; full packaging still Phase 6)

Two things the app currently assumes are on the host:

- **`pdftotext` (poppler)** — `materials/text_extractor.ex` shells out to it. A desktop app can't ask users to `brew install poppler`. Options: (a) detect-and-guide — onboarding checks `System.find_executable("pdftotext")` and shows per-OS install instructions, PDF ingestion disabled until present; (b) bundle a static `pdftotext` per platform in the release; (c) replace with an in-BEAM extractor (Rustler + `pdf-extract`). **Recommend (a) now (cheap, ships), (b) at packaging time (Phase 6).** Done now (early slice of (a)): `TextExtractor.pdftotext_available?/0` for a future onboarding check, plus a specific/actionable error message (mentions poppler + per-OS install commands) when `System.cmd/3` raises `ErlangError{original: :enoent}` because the binary isn't on `PATH`, surfaced through `Material.status = :error` / `processing_error` the same way other extraction failures already are (via `Workers.MaterialIngest`).
- **`sqlite-vec`** — already a hex dep shipping precompiled loadable extensions per platform; verify it rides along in `mix release` output on all three OSes (it should — it lives in the dep's `priv/`). Confirmed by inspection (2026-07): it's not a static asset bundled straight into the hex package — `sqlite_vec`'s `mix.exs` adds a custom `:download_sqlite_vec` compiler step that uses `octo_fetch` to download the matching precompiled loadable extension from the `asg017/sqlite-vec` GitHub releases (checksum-verified) for darwin/linux/windows × amd64/arm64, landing at `deps/sqlite_vec/priv/<version>/vec0.{dylib,so,dll}` — verified locally: `deps/sqlite_vec/priv/0.1.5/vec0.dylib` (arm64 Mach-O) appeared after `mix deps.get && mix compile`, and gets copied to `_build/<env>/lib/sqlite_vec/priv/...` like any other dep's `priv/`, so it flows into `mix release` untouched. No system-wide install needed at runtime, but the download happens over the network at **compile time** (part of `deps.compile`), which Phase 6 needs to account for (vendor the downloaded `priv/` dirs or ensure release-build machines/CI have network access) rather than assuming it's baked into the hex package tarball.
- **Ollama** — stays an optional external service; onboarding detects it (`GET /api/tags`) and links install/model-pull instructions. The OpenAI/Gemini embedding backends (3.2) remove it as a hard requirement for RAG. Done now: `Equuleus.LLM.Backend.Ollama.available?/0` does the `GET /api/tags` check (short timeout, no retry) and returns `{:ok, model_names} | {:error, reason}` for a future onboarding screen to call.

---

## Phase 3 — Settings in SQLite — ✅ Complete (all four items landed)

### 3.1 `Equuleus.Settings` context (M) — ✅ Done

Implemented close to as planned, one deliberate simplification: a generic `key`/`value` store (two Ecto schemas over one table — `Setting` for plaintext, `SecretSetting` for Cloak-encrypted, since Ecto types are per-schema not per-row) rather than bespoke named accessors — there's no Settings UI writing `materials_dir`/`onboarding_completed` yet (those are Phase 4/5), so building typed accessors for settings that don't exist yet would've been speculative. `:persistent_term` cache, write-through (not just invalidate) so a `put` is immediately visible to the next `get` in the same process. Cloak key derived at runtime from `Equuleus.Bootstrap`'s secret outside `:test`; a fixed key in `:test` (mirroring how `secret_key_base` is already handled there) so tests never touch `Equuleus.Bootstrap`. Plugs into `Equuleus.Config`'s DB-override seam from Phase 1.

### 3.2 Provider metadata + OpenAI & Gemini backends (L) — ✅ Done (gap closed 2026-07-14, see below)

Make the provider layer *self-describing* so the Settings UI is generic:

- Extend the `Equuleus.LLM.Backend` behaviour with `config_spec/0` → declarative field list (`[%{key: :api_key, type: :secret, label: ..., required: true}, %{key: :base_url, ...}, %{key: :chat_model, type: :model_select}, ...]`), `capabilities/0` (`[:chat, :streaming, :embeddings, :tools]`), and `test_connection/1` (Ollama: `GET /api/tags`; others: 1-token chat). The Settings page renders one card per registry entry from this metadata — **adding a provider never touches the settings UI.**
- New backends, each ~250 lines patterned on the existing two (raw HTTP via Req):

| Provider | Chat | Streaming | Embeddings | Auth |
|---|---|---|---|---|
| Anthropic (existing) | `POST /v1/messages` | SSE | ❌ | `x-api-key` |
| Ollama (existing) | `POST /api/chat` | NDJSON | ✅ `/api/embed` | none |
| OpenAI (new) | `POST /v1/chat/completions` | SSE | ✅ `/v1/embeddings` | Bearer |
| Gemini (new) | `models/{m}:generateContent` | `:streamGenerateContent` | ✅ `:embedContent` | `x-goog-api-key` |

- Tool-call translation lives in `chat/agent.ex` (`to_backend_message/2`) — add OpenAI (`tools: [%{type: "function", ...}]`) and Gemini (`functionDeclarations`) arms; normalize `stop_reason` to the existing atom set. Verify current model names at implementation time.
- Embedding provider becomes a real setting. **Invariant to enforce, not just document**: the `chunk_embeddings` vec0 table is hardcoded to `FLOAT[768]` (nomic-embed-text). Store `{embed_provider, embed_model, dimension}` in settings when first embedding; on change, require an explicit re-embed (drop + recreate the vec table at the new dimension, re-enqueue `:embed` jobs) with a clear warning UI. This same check guards *opening a foreign DB* (4.2).
- Tests mirror the existing backend tests with `Req.Test` plugs; extend `llm/pricing.ex` with the new models.

**Gap — closed 2026-07-14 (`7e1aed4`)**: the embedding-dimension invariant/guard is now implemented. Rather than a static model→dimension table (embed models are free-text config, so a hardcoded table would go stale), `Equuleus.RAG.probe_embedding_dimension/2` determines dimension by actually embedding a trivial string through the candidate backend and measuring the returned vector's length. The committed `{provider, model, dimension}` is tracked via `Equuleus.Settings` under `Equuleus.RAG.committed_embedding`, self-bootstrapped on the first embedding a database ever stores. `SettingsLive`'s `set_embed_backend` now probes-and-compares before switching: same/no-existing-dimension switches immediately, a genuine mismatch (with existing chunks) opens a confirmation modal showing old→new dimension and affected chunk count; only on confirm does `Equuleus.RAG.switch_embedding_dimension/3` drop+recreate the `chunk_embeddings` vec0 table at the new width and re-enqueue re-embed jobs (new `Equuleus.Workers.EmbedChunk`, on the already-provisioned `:embed` queue) for every chunk. `insert_embeddings/2` (now public) independently rejects any dimension-mismatched vector with `{:error, {:dimension_mismatch, expected, got}}` as a defensive boundary check, not just a UI-level guard. `probe_embedding_dimension/2` and `compare_embedding_dimension/1` are exposed as clean public functions on `Equuleus.RAG` specifically so 4.2 (opening a foreign DB) can reuse the same probe-and-compare logic without duplicating it.

### 3.3 `SettingsLive` at `/settings` (M–L) — ✅ Done, scoped down (see below)

New nav entry + route. Implemented:

- **AI Providers** — one card per registry provider, genuinely auto-rendered from `config_spec/0`/`capabilities/0` (not four hand-written templates — verified generic against two different backends' specs in tests) — masked write-only secret inputs, capability badges, **Test connection** button with ✓/✗ inline. Active chat backend + active embedding backend pickers, both fully wired through `Equuleus.Config`/`Equuleus.Settings` into `Equuleus.LLM.default_backend/0`/`embed_backend_name/0` — picking either takes effect immediately, no other code changes needed. **Caveat**: the embedding-backend picker is unguarded per the 3.2 gap above — don't switch it away from Ollama yet without also doing that follow-up.
- **SEC EDGAR** — contact/user-agent settings for `Equuleus.Edgar` and `Equuleus.Scraper`, wired through the same `Equuleus.Config` path the env vars used to feed.
- **Prompts** — full CRUD + set-default on presets (3.4), via a modal form.
- **Setup guides / collapsible "where to get a key" text** — not built (cheap to add later, just didn't happen this pass).

**Deliberately not built** (would have been dead UI — the features they control don't exist yet): **Data & Storage** (needs Phase 4.2's DB-switch mechanics and 4.3's materials-dir setting), **General**'s "show welcome screen" toggle (needs Phase 5's onboarding flow). Revisit this LiveView when those phases land — add sections, don't rebuild it.

Found and fixed in passing: `Equuleus.Config.resolve/3` only ever checked `Equuleus.Settings.get/2`, so any secret written via `put_secret/2` (i.e. every provider API key entered through this new UI) was invisible to config reads and silently fell back to the `Application` default. Now checks both `get/2` and `get_secret/2`.

### 3.4 System-prompt / scenario presets (M) — ✅ Done

Implemented as planned: `prompt_presets` table (`name`, `description`, `content`, `is_default`, with a partial unique index enforcing at most one default at the DB level) seeded with the current prompt as "Financial research"; full CRUD reachable from Settings (3.3); a scenario picker on `ChatLive`'s new-conversation flow, defaulting to the default preset and only setting `system_prompt_override` when a non-default one is chosen (so default-path behavior is unchanged). (Fine-tuning stays out of scope — presets + RAG are the practical equivalent.)

Bug caught during implementation: the original `set_default_prompt_preset/1` built its "set true" update from an `Ecto.Changeset` off the caller's struct — if that struct's in-memory `is_default` was already `true` (e.g. re-promoting a previously-default preset after another one had taken over), the changeset saw no diff and silently skipped the write. Fixed by using `Repo.update_all/2` for that half instead of a changeset, so it's an unconditional direct write.

---

## Phase 4 — User-controlled data location — ✅ Complete

### 4.1 Native file/dir dialogs (S–M) — ✅ Done (`a5da99d`)

`Equuleus.Desktop.Dialog` — thin wrapper over `:wx` `wxFileDialog`/`wxDirDialog`, plus `EquuleusWeb.Components.PathPicker`, a plain path-text-input fallback LiveComponent for `:web` mode. `open_file/1`, `save_file/1`, `open_directory/1` all return `{:ok, path} | :cancelled | {:error, reason}`, and return `{:error, :unsupported}` outside `:desktop` ui_mode without touching `:wx` at all. Wx-env sharing: reuses `Desktop.Env.wx_env/0` (the `:desktop` OTP app's own singleton `:wx.new/1` environment, already running regardless of whether a `Desktop.Window` exists) via `:wx.set_env/1` in the calling process, rather than creating a second `:wx.new/1` environment — the elixir-desktop backend's own comments flag a second wx instance as unsafe on macOS. All `:wx` calls go through the same `apply/3`-based indirection the `desktop` dependency itself uses internally, so the module compiles clean under `--warnings-as-errors` even where `:wx` isn't available (headless CI). `PathPicker` sends `{:path_selected, id, path}` to the parent LiveView on submit. Real end-to-end desktop-mode dialog interaction wasn't manually clicked through (no safe way to script native GUI clicks) — verified instead by reading `deps/desktop` source and confirming exact function/arity against this machine's real `wx-2.5.3` via `module_info/1`, same verification bar as 2.4's `pdftotext`/Ollama detection. Used by 4.2, 4.3, and (later) onboarding.

### 4.2 Choose / create / switch the database file (M–L) — ✅ Done (`f2eb31b`)

New `Equuleus.Database` context + a "Data & Storage" section in `SettingsLive` (sits between "AI Providers" and "SEC EDGAR"), built exactly as planned:

- **Create new database…** / **Open existing database…** — `Dialog.save_file/1`/`open_file/1` on desktop, `PathPicker` live components in `:web` mode.
- **Validation pipeline**, all against the candidate file directly via a standalone read-only `Exqlite.Sqlite3.open/2` connection (never disturbing the running `Repo`): SQLite magic-header check (first 16 bytes via `IO.binread/2`, cheaper than opening), `PRAGMA integrity_check`, schema fingerprint against `sqlite_master`, and pending-migrations detection (diffs the on-disk migration files under `Ecto.Migrator.migrations_path/1` against the candidate's `schema_migrations` rows — reflects what the code *would* migrate to, not the running repo's applied set). Pending migrations → backup-then-migrate prompt, not a hard rejection.
- **Switch mechanics**: `Equuleus.Database.switch_to/1` writes the new path via a new `Equuleus.Bootstrap.put_database_path/1` (preserving `secret_key_base`) **and** `Application.put_env(:equuleus, Equuleus.Repo, database: new_path)` — the bootstrap-file write alone doesn't affect the already-booted app env (`runtime.exs` only runs at boot), so the `put_env` is what makes the restarted `Repo` actually rebind — then restarts the `Equuleus.Persistence` subtree via `Supervisor.terminate_child/2` + `restart_child/2` against the top-level `Equuleus.Supervisor`. Live restart worked cleanly in testing (proven against a real temp SQLite file, not a mock) — the plan's documented relaunch-prompt fallback exists only as the error path if `restart_child/2` ever returns `{:error, _}`, and wasn't needed.
- Broadcasts `{:database_switched, path}` on PubSub topic `"database"` (`Equuleus.Database.subscribe/0`); `SettingsLive` itself subscribes today (updates shown path, runs the post-switch embedding-dimension check below) — other LiveViews (chat/materials/companies) aren't wired as subscribers yet, that's for whoever needs live-refresh-on-switch next.
- **Embedding-dimension conflict on open**: runs on the `:database_switched` broadcast (after the new DB is live, so its own `committed_embedding` setting can be read), reusing `RAG.probe_embedding_dimension/2` + `compare_embedding_dimension/1` + `switch_embedding_dimension/3` from the 3.2-gap work — no reimplementation. Skipped when the opened DB has no chunks yet.
- Shows current database path + a "Reveal in Finder/Explorer" button (desktop-only, branches on `:os.type()`: `open --reveal` / `explorer /select,` / `xdg-open`).

**Note for later**: `Persistence.skip_migrations?/0` returns `true` unless `RELEASE_NAME` is set, so auto-migration on switch (via the `Ecto.Migrator` child already in `Persistence`) only actually runs in a packaged release — a bare `mix`/dev-desktop run won't auto-migrate a newly-created or older DB on switch today. One-line fix (explicit `Ecto.Migrator.run` call in `switch_to/1`) if dev-desktop auto-migrate-on-switch is ever wanted; not done here to avoid deviating from "let the normal migration path run it."

### 4.3 Materials storage directory (M) — ✅ Done (`dd63d74`)

All user files stay on the user's PC at a path they choose:

- New setting `materials_dir` (`Equuleus.Materials.materials_dir/0`/`put_materials_dir/1`, via `Equuleus.Settings`), default `Paths.default_materials_dir()`. Per-database, not machine-wide — settings live in the current SQLite DB, and stored relative paths are only meaningful alongside the DB row that recorded them, so this follows the database rather than the OS install.
- **Stopped writing to `priv/uploads/`** — `materials_live.ex` uploads now go straight into the configured `materials_dir`.
- `Material.file_path` is now stored **relative to `materials_dir`**, resolved via `Materials.absolute_path/1`. A data migration (`priv/repo/migrations/20260714120000_relocate_materials_to_configured_dir.exs`, delegating to `Equuleus.Materials.StorageMigration.run/1`) rewrites any pre-existing absolute paths and physically moves the files (copy → SHA-256 verify → delete original), skipping already-relative and URL-sourced materials, tolerating a missing source file without crashing. No real files existed to move when this landed in this repo's own dev/test databases — verified as a clean no-op, with the move logic itself exercised against real temp files in tests.
- Changing the directory in Settings ("Materials" subsection, sibling to the "Database" subsection inside "Data & Storage"): dir-dialog/`PathPicker` → explicit "Move existing files" (copy, verify, delete) vs. "Leave in place" (old directory recorded in a `legacy_dirs` setting list; `absolute_path/1` falls back to checking it before erroring).
- Chat-attachment persistence under `materials_dir/chat/` — skipped as the plan's own "S, nice-to-have" scope allowed.

**Process note**: this piece was built in an isolated worktree that forked before Wave 1/4.2 landed and, unlike the sibling 4.2 agent, didn't notice and catch up — it independently rebuilt duplicate (smaller, untested) copies of `Equuleus.Desktop.Dialog`/`EquuleusWeb.Components.PathPicker` and a second "Data & Storage" `<section>`. Caught before merging (a plain `git merge` would have silently duplicated modules and UI sections) by diffing the branch against its actual base commit rather than assuming staleness away. Reconciled by hand rather than re-delegating: the materials-only files (`materials.ex`, `storage_migration.ex`, `materials_live.ex`, the migration, and tests) applied cleanly since master hadn't touched them; the `Dialog`/`PathPicker` duplicates were discarded in favor of the real ones from 4.1; the duplicate settings section's Materials `<div>` and its handlers were manually transplanted into the real "Data & Storage" section 4.2 already built, at the exact sibling-slot comment 4.2 had left for this purpose.

---

## Phase 5 — First-run splash / onboarding wizard — ✅ Complete

`OnboardingLive` at `/welcome`, shown when `onboarding_completed` is false (the `Desktop.Window` `url:` callback picks the start path via `Equuleus.Config.welcome_path/0`). Re-runnable from Help → Setup guide and Settings → General.

Steps (each skippable; everything editable later in Settings):

1. **Welcome** — what Equuleus does, local-first note.
2. **Data location** — prefilled defaults for DB path + materials dir; create/open DB (full 4.2 validation flow, immediate switch) via Dialog / PathPicker; materials dir draft until Finish.
3. **SEC EDGAR contact** — email → builds `"Equuleus (email)"` user agent for Edgar + Scraper; fair-access one-liner.
4. **AI provider** — shared `ProviderCard` component (extracted from Settings); chat + embed pickers; Ollama auto-detect; `pdftotext` check with install hint.
5. **Finish** — summary; ☑ "Show this screen on startup"; commits drafts + `onboarding_completed` atomically; navigates home.

Also: Settings **General** section (startup toggle + re-run link); MenuBar File → Settings… / Help → Setup guide; `Layouts.onboarding/1` nav-free shell. Wizard state lives in the LiveView until Finish, except step 2 DB create/open which switches immediately so settings land in the opened database.

---

## Phase 6 — Packaging & distribution

### 6.1 Installers via Desktop.Deployment (L)

- `mix release` + [elixir-desktop/deployment](https://github.com/elixir-desktop/deployment): macOS `.app`/`.dmg` (signing/notarization is its own sub-task), Windows NSIS installer, Linux (AppImage or plain tarball first).
- App icons (window, taskbar, installer), `.app` metadata.
- Bundle `pdftotext` per platform here (2.4 option b) if the detect-and-guide UX proved annoying.
- Verify `sqlite-vec` + esbuild/tailwind static assets land correctly in each bundle (`mix assets.deploy` in the release pipeline).

### 6.2 CI build matrix (M)

Extend the existing CI: keep `mix precommit` on Linux for every PR (headless, `:web` mode — 2.2); add a release-tag workflow building the three platform bundles as artifacts (macOS + Windows runners).

---

## Phase 7 — Features & extensibility — ✅ Complete

### 7.1 "Update data" button (M) — ✅ Done (`7265074`)

`CompaniesLive`: an "Update data" button enqueues one `Workers.CompanySync` per **active** company via `Companies.enqueue_sync_all/1` (`Oban.insert_all`), with Oban `unique: [period: 600, keys: [:company_id], …]` so double-clicks don't stack; the `sync` queue concurrency (3) + EDGAR rate limiter handle load. Per-row live status via existing sync PubSub subscriptions on the list; `CompanyLive` uses `Companies.enqueue_sync/1`.

### 7.2 Data-source adapter pattern (L) — ✅ Done (`4a237ef`, `887c3a3`)

- **7.2a**: `Equuleus.DataSource` behaviour + `Equuleus.DataSource.Edgar` + `Equuleus.DataSources` registry. SEC camelCase / Archive URLs / companyfacts nesting normalized at the adapter; `CompanySync` / `Companies.sync_profile` / `Financials.sync_facts` consume normalized shapes (legacy raw payloads still accepted for fixtures).
- **7.2b**: `companies.source` column (default `"edgar"`); sync resolves `DataSources.fetch!(company.source)`. Add-company adapter picker stays hidden (single source); copy softened off hard-coded "SEC's ticker directory".

### 7.3 Extension points doc (S) — ✅ Done

[`docs/extending.md`](extending.md) — how to add an LLM provider, data source, chat tool, material kind, or prompt preset, plus a PR review checklist.

---

## Phase 8 — Ongoing quality (as-time-allows)

- **8.1 Pricing table (S)** — `llm/pricing.ex` has one entry (`claude-opus-4-8`); add entries for all configured models across the four providers and make "cost unavailable" explicit in the UI. Rates in settings/DB so updates don't need an app release.
- **8.2 Split the large LiveViews (M, incremental)** — `chat_live.ex` (~510), `materials_live.ex` (490), `company_live.ex` (~400), `companies_live.ex` (~360): extract upload handling, citation linkification, token/cost display into components — opportunistically when touching each view.
- **8.3 `documents.source_id` integrity (M)** — polymorphic non-FK; structural fix is splitting into nullable `filing_id`/`material_id`/`attachment_id` FKs with `on_delete: :delete_all`; minimum is an orphan-sweep Oban janitor. More important once users switch between DB files.
- **8.4 Test gaps (S–M)** — cover `evals.ex` + the eval mix task; settings resolution precedence; DB-switch flow (validate/migrate/reject paths); onboarding completion; backend contract tests for OpenAI/Gemini; coverage tooling (`excoveralls`) in CI.

---

## Execution order & dependencies

```
Phase 1 (foundations)
  1.1 config helper ─────────┐
  1.2 Paths + bootstrap ──┐  ├──► 3.1 settings context ──► 3.3 settings UI ──► 5 onboarding
  1.5 backend dedup ──► 3.2 backends/config_spec ──┘              ▲
  1.3 supervision, 1.4 hardening, 1.6 de-server (independent)     │
                                                                  │
Phase 2 (desktop shell)                                           │
  2.1 desktop conversion ──► 2.2 dual-mode ──► 2.3 menubar        │
  2.4 native-dep audit (informs 6.1)                              │
                                                                  │
Phase 4  4.1 dialogs ──► 4.2 DB switch ──► 5                      │
         4.3 materials dir ──────────────► 5 ─────────────────────┘

Phase 6 packaging (after 2 + 5 give something worth shipping)
Phase 7 features (7.1 anytime; 7.2/7.3 own track)
Phase 8 opportunistic
```

**Suggested milestones:**

1. **M1 — runs as a desktop app**: 1.2 + 1.6 + 2.1 + 2.2. The app opens in a native window, stores data in the OS user-data dir, no env vars required to boot (LLM still env-configured temporarily).
2. **M2 — fully self-configuring**: 1.1 + 1.5 + 3.1 → 3.3 (+ 3.2 at least for `config_spec` on the existing two providers). Every env var has a Settings-UI equivalent.
3. **M3 — user-owned data + onboarding**: 4.1 → 4.3, then Phase 5. First-run experience complete.
4. **M4 — distributable**: Phase 6 installers; OpenAI/Gemini (rest of 3.2) and 3.4 presets round out the release.
5. Then 7.x extensibility and 8.x quality as ongoing tracks.

---

## Progress Log

### 2026-07-13 — Phase 1 (Foundations) complete

All six Phase 1 items implemented in parallel (four isolated worktree agents), each verified independently (`mix precommit`: compile --warnings-as-errors, deps.unlock --unused, format, full test suite) before being merged into `master` one at a time, re-verifying after each merge. Final state: 200 tests passing, `mix precommit` clean.

| Item | Commit | Notes |
|---|---|---|
| 1.6 Strip server-deployment scaffolding | `098919c` | Removed `dns_cluster`/`swoosh`/`Equuleus.Mailer`/`/dev/mailbox`; pinned `ecto_sqlite3` and `lazy_html` to `~>` constraints; trimmed dead SSL/mailer guidance comments from `runtime.exs`. |
| 1.1 Config resolution helper | `88cdc72` | New `Equuleus.Config` (`get/3`, `fetch!/2`, `req_options/2`) replacing the duplicated `defp config` boilerplate in `llm.ex`, `edgar.ex`, `scraper.ex`, and both backends; DB-override seam left as a one-line comment for Phase 3. |
| 1.2 `Equuleus.Paths` + bootstrap file | `f53334a` | New `Equuleus.Paths` (OS user-data dir via `:filename.basedir/2`), `Equuleus.Bootstrap` (JSON file holding `database_path` + generated `secret_key_base`), and `Equuleus.Persistence` supervisor (`Repo` → `Migrator` → `Oban` → `TickerCache`, `:rest_for_one`) replacing the individually-listed children in `application.ex`. `DATABASE_PATH` env var still honored as an override; `:test` env untouched. |
| 1.3 Supervise agent/streaming tasks | `86cdfe4` | `Equuleus.TaskSupervisor` added to the application tree; `Chat.Agent` and both backends' `stream_chat/4` now run under `Task.Supervisor.start_child/2`; the stream timeout now calls `Task.Supervisor.terminate_child/2` instead of abandoning the task; crashes are caught and reported to the LiveView (`{:agent_error, ...}`) before re-raising. |
| 1.4 Error-handling hardening | `86cdfe4` | `chat_live.ex` uses `Integer.parse/1` for conversation ids and citation markers (bad input → flash + redirect, not a crash); `Equuleus.LLM.backend_module/1` returns `{:error, :unknown_backend}` instead of raising; `chat/agent.ex`'s `content_blocks` match is defensive; both backends decode SSE/NDJSON payloads defensively, surfacing `{:llm_stream_error, ...}` instead of raising on malformed provider output. |
| 1.5 Deduplicate LLM backends | `86cdfe4` | New `Equuleus.LLM.StreamParser` (shared buffer-splitting/drain/decode logic) used by both `anthropic.ex` and `ollama.ex`; new `Equuleus.EctoHelpers` (`to_date/1`, `insert_in_batches/5`) replacing duplicated code in `companies.ex`, `financials.ex`, `rag.ex`. |

Landed together with items 1.3–1.5 (combined into one workstream since all three touch the same files): commit `86cdfe4`, message `refactor: supervise LLM agent tasks and harden stream/error handling`.

Two merges required manual conflict resolution (both `application.ex` and, once, `llm.ex`/`runtime.exs`) — expected, since 1.2, 1.3, and 1.6 all touch `application.ex`, and 1.1/1.4 both touch `llm.ex`'s `default_model/1`. Resolved by keeping `Equuleus.Persistence` (1.2) + adding `Task.Supervisor` alongside it (1.3), rather than reintroducing the individually-listed `Oban`/`DNSCluster` children either merge had branched from.

**Environment notes observed during this pass**: local Ollama has `nomic-embed-text` (matches config default) but not `qwen3` (config's default chat model) — only `qwen2.5-coder:1.5b` is pulled. No `ANTHROPIC_API_KEY` is set in this environment. Neither blocked Phase 1 (no LLM calls were needed for these refactors' tests, which use `Req.Test` plugs), but end-to-end manual testing of the chat feature will need either `ollama pull qwen3` (or an `OLLAMA_CHAT_MODEL` override to `qwen2.5-coder:1.5b`) or an Anthropic API key.

**Next up**: Phase 2 (elixir-desktop shell) — needs confirming `:wx` availability in this environment before attempting 2.1, since that's a hard runtime dependency of the `desktop` hex package.

### 2026-07-13 — Phase 2 (Desktop shell) complete

`:wx` confirmed available on this machine (Homebrew Erlang build ships `wx-2.5.3`; `application:load(wx)` succeeds). User pulled `qwen3:8b` locally (note: Ollama treats this as distinct from the bare `qwen3` tag the config defaults to — use `OLLAMA_CHAT_MODEL=qwen3:8b` for manual testing, or `ollama pull qwen3` for an exact match). No `ANTHROPIC_API_KEY` available in this environment; not a blocker since Ollama is a fully working backend and Phase 2 needed no LLM calls at all.

Two workstreams, again in isolated worktrees, verified independently then merged into `master` one at a time. Final state: 207 tests passing, `mix precommit` clean, confirmed no stray `:wx`/GUI process after `mix test` (checked via `ps aux`).

| Item | Commit | Notes |
|---|---|---|
| 2.4 Native-dependency audit | `16f7311` | `TextExtractor.pdftotext_available?/0` + specific/actionable error (names poppler, per-OS install) instead of an opaque `ErlangError{original: :enoent}` when `pdftotext` is missing; `Ollama.available?/0` (`GET /api/tags`, short timeout, no retry) for a future onboarding check; confirmed `sqlite_vec` downloads its precompiled extension from GitHub releases at **compile time** (not bundled in the hex tarball) — Phase 6 needs network access (or vendored `priv/`) on release-build machines. |
| 2.1 + 2.2 + 2.3 Desktop shell conversion | `1590556` | `{:desktop, github: "elixir-desktop/desktop"}` (hex 1.5.3 doesn't compile against current `phoenix_html`/`phoenix_live_view` — see corrected 2.1 notes above), pinned to a commit SHA. `Desktop.Endpoint` + runtime-gated `Desktop.Auth` plug. `ui_mode` (`:desktop`/`:web`) resolved in `runtime.exs`, hard-forced to `:web` in `:test` (regression-tested in `test/equuleus/application_test.exs`). Minimal `EquuleusWeb.MenuBar` (Quit, About). |

No merge conflicts on 2.4 (auto-merged cleanly, including into this same plan doc's 2.4 section). The desktop-shell merge (2.1–2.3) also auto-merged cleanly despite heavy overlap with `application.ex`/`runtime.exs` from Phase 1 — the branch's diff regions didn't collide with what had landed since it forked. Required a `mix deps.get` after cherry-picking (new git dependency) before `mix format`/`compile`/`test` would run.

**Next up**: Phase 3 (Settings in SQLite) — `Equuleus.Settings` context, provider `config_spec/0` metadata, and the OpenAI/Gemini backends. This is the point where the app stops needing any env vars at all for LLM config.

### 2026-07-13 — Phase 3 (Settings in SQLite) complete

Two waves. Wave 1 (three genuinely independent workstreams, parallel worktrees): 3.1 (Settings context), 3.2 (OpenAI/Gemini backends + provider metadata), 3.4 (prompt presets) — none of these needed each other to exist first. Wave 2 (one workstream, after Wave 1 merged): 3.3 (Settings LiveView), which does depend on both 3.1 and 3.2. Each verified independently (`mix precommit`) before merging into `master` one at a time, re-verifying after each. Final state: **294 tests passing, `mix precommit` clean.**

| Item | Commit | Notes |
|---|---|---|
| 3.1 Settings context | `59ee9e9` | See corrected 3.1 section above. |
| 3.2 OpenAI/Gemini backends | `f9118e1` | Models picked for multi-source pricing/name reliability: `gpt-4.1` ($2/$8 per 1M in/out), `gemini-2.5-pro` ($1.25/$10, ≤200k context tier). Env vars `OPENAI_API_KEY`, `GEMINI_API_KEY`. Gemini tool-call results have no natural `id` in the API — matched by `name` instead, unlike OpenAI/Anthropic. See the 3.2 gap note above (embedding-dimension guard not built). |
| 3.4 Prompt presets | `942b92e` | See corrected 3.4 section above (includes the `set_default_prompt_preset/1` bug fix). |
| 3.3 Settings UI | `013bbd2` | See corrected 3.3 section above (includes the `Equuleus.Config.resolve/3` secret-blindness bug fix). |

Two merges needed manual conflict resolution: 3.1 into master conflicted on `application.ex` (adding `Equuleus.Vault` alongside the Phase 2 `desktop_window_children()` change — both needed, not either/or) and `mix.exs` (adding `cloak_ecto` alongside the Phase 2 `:desktop` git dep — same resolution). 3.2 into master conflicted on `ollama.ex`: the Phase-2 native-dependency-audit workstream had already added `Ollama.available?/0`, and the 3.2 agent — apparently without finding it — independently built an equivalent `/api/tags` check inside `test_connection/1`. Resolved by keeping `available?/0` as the low-level primitive and making `test_connection/1` delegate to it (wrapping the result in `%{models: ...}` to match the informativeness the 3.2 agent intended), rather than keeping two near-duplicate implementations.

**Two things flagged for follow-up, not yet done**:
1. The embedding-dimension invariant (3.2's gap) — the Settings UI can now select any embedding backend, but nothing stops mixing incompatible vector dimensions in the `chunk_embeddings` table. Do this before recommending the embedding-provider picker for anything but Ollama.
2. `SettingsLive` (3.3) intentionally excludes Data & Storage (Phase 4) and the onboarding toggle (Phase 5) sections — add them when those phases land, don't rebuild the page.

**Next up**: Phase 4 (User-controlled data location) — native file/dir dialogs, DB switch/create/open, and the materials storage directory setting. This is also where the 3.2 embedding-dimension gap above gets a natural second call site (validating a foreign DB's embedding dimension on open) — worth closing both at once.

### 2026-07-14 — Phase 4 (Wave 1): native dialogs + embedding-dimension gap closed

Two genuinely independent pieces, parallel worktree agents: 4.1 (native dialogs) and the 3.2 embedding-dimension gap (deliberately paired, since 4.2's DB-switch will reuse the same probe-and-compare logic to validate a foreign database's embedding dimension on open — see the plan's own note above). Both verified independently (`mix precommit`) before merging into `master` one at a time. Unlike every prior phase, **both merges were clean fast-forward/auto-merges — no manual conflict resolution needed** (the two pieces touch disjoint files: `lib/equuleus/desktop/`, `lib/equuleus_web/components/path_picker.ex` vs. `lib/equuleus/rag.ex`, `lib/equuleus/workers/embed_chunk.ex`, `lib/equuleus_web/live/settings_live.ex`). Final state: **331 tests passing, `mix precommit` clean.**

| Item | Commit | Notes |
|---|---|---|
| 4.1 Native file/dir dialogs | `a5da99d` | See corrected 4.1 section above. |
| 3.2 gap: embedding-dimension guard | `7e1aed4` | See corrected 3.2 section above. |

**Next up**: 4.2 (DB choose/create/switch), which depends on both pieces landed here — the `Equuleus.Desktop.Dialog` open/save-file pickers for choosing a `.db` path, and `Equuleus.RAG.probe_embedding_dimension/2` + `compare_embedding_dimension/1` for rejecting/offering-re-embed on a foreign DB whose embedding dimension doesn't match the active backend. Then 4.3 (materials directory), which also depends on 4.1's dialogs and reuses the "Data & Storage" Settings section 4.2 will create.

### 2026-07-14 — Phase 4.2 (DB choose/create/switch) complete

One workstream (worktree agent), verified (`mix precommit`) before merging into `master`. Clean fast-forward, no conflicts. Final state: **348 tests passing, `mix precommit` clean.**

| Item | Commit | Notes |
|---|---|---|
| 4.2 DB choose/create/switch | `f2eb31b` | See corrected 4.2 section above — new `Equuleus.Database` context, `Bootstrap.put_database_path/1`, live `Equuleus.Persistence` subtree restart (proved against a real temp SQLite file), validation pipeline, embedding-dimension conflict check reusing the 3.2-gap `RAG` functions. |

The "Data & Storage" section in `SettingsLive` is structured as a `<div id="database-settings">` "Database" subsection inside the `<section>` — a future "Materials" subsection (4.3) is meant to be added as a sibling `<div>` inside the same `<section>`, reusing the same desktop-vs-`PathPicker` branching pattern, without restructuring what's there.

**Next up**: 4.3 (materials storage directory) — stop writing to `priv/uploads/`, add the `materials_dir` setting, and slot a "Materials" subsection into the "Data & Storage" section just built.

### 2026-07-14 — Phase 4.3 (materials storage directory) complete — Phase 4 fully done

One workstream (worktree agent), but this is the first Phase-4 merge that needed real manual reconciliation. The worktree had forked before 4.1/4.2 landed and, unlike the 4.2 agent's worktree (which had the same problem and self-corrected by rebasing), it assumed its stale base *was* current master and rebuilt duplicate copies of `Equuleus.Desktop.Dialog`, `EquuleusWeb.Components.PathPicker`, and a second "Data & Storage" `<section>` in `SettingsLive` rather than reusing the real ones. Caught before merging by diffing the branch against its actual merge-base commit instead of trusting the agent's own "master is current" claim. Rather than re-delegating, the orchestrator reconciled by hand: cherry-picked the genuinely-new materials-only files directly (`materials.ex`, `materials/storage_migration.ex`, `materials_live.ex`, `workers/material_ingest.ex`, `config/test.exs`, the migration, and their tests — none conflicted, master hadn't touched them since the branch's fork point), discarded the duplicate `Dialog`/`PathPicker` modules in favor of 4.1's real ones, and manually transplanted the duplicate section's "Materials" `<div>` + its `handle_event`/`handle_info` clauses into the real "Data & Storage" section 4.2 had already built — including fixing an Elixir compiler warning-as-error from `def handle_event/3` clauses no longer being grouped contiguously once interleaved with unrelated `defp` helpers, a mistake made once during the transplant. Final state: **367 tests passing, `mix precommit` clean** (one streaming-test flake seen mid-run reproduced on a different backend/file each time under this session's background-agent load — confirmed pre-existing and unrelated, not caused by this change, matching what both the 4.1 and 4.2 agents independently already flagged).

| Item | Commit | Notes |
|---|---|---|
| 4.3 Materials storage directory | `dd63d74` | See corrected 4.3 section above, including the worktree-staleness process note. |

**Lesson for future waves**: a clean `git merge`/fast-forward is not sufficient evidence a worktree branch is safe to land — diff it against its actual merge-base first when a branch might have been created before other same-phase work landed, especially for any branch whose prompt described dependencies ("depends on 4.1/4.2") that a plain merge wouldn't surface as conflicting if the agent re-created equivalent-but-different code instead of importing the real thing.

**Phase 4 complete.** All of 4.1 (native dialogs), the 3.2 embedding-dimension gap, 4.2 (DB choose/create/switch), and 4.3 (materials directory) are on `master`. **Next up**: Phase 5 (first-run splash/onboarding wizard), which depends on 3.1, 3.3, 4.1, and 4.2 — all now satisfied.

### 2026-07-14 — Phase 5 (first-run onboarding wizard) complete

One workstream on `master` (no parallel worktrees — everything converges on one LiveView + a shared provider-card extract). Verified with `mix compile --warnings-as-errors`, `mix format`, and a full `mix test` pass (**376 tests**). Pre-existing streaming/`assert_receive` 100ms flakes under parallel load still appear occasionally mid-suite (same note as Phase 4); re-runs come back clean and are unrelated to onboarding.

| Item | Commit | Notes |
|---|---|---|
| 5 Onboarding wizard | `d44f1c4` | `EquuleusWeb.OnboardingLive` at `/welcome`; extracted `EquuleusWeb.Components.ProviderCard`; `Config.welcome_path/0` / `onboarding_completed?` / `show_welcome_on_startup?`; desktop `url:` + MenuBar Setup guide / Settings; Settings General section; `TextExtractor.pdftotext_install_hint/0`; `Layouts.onboarding/1`. |

**Phase 5 complete.** **Next up**: Phase 6 (packaging & distribution) for a shippable install, or Phase 7.1 ("Update data" button) as an independent smaller feature anytime.

### 2026-07-14 — Phase 7 (features & extensibility) complete

Three feature commits on `master` (7.1 → 7.2a → 7.2b), then `docs/extending.md` + this progress update. Packaging (Phase 6) deferred; 7.1/7.2/7.3 are independent of installers.

| Item | Commit | Notes |
|---|---|---|
| 7.1 Bulk Update data | `7265074` | `Companies.enqueue_sync/1` + `enqueue_sync_all/1`; CompaniesLive button + PubSub row badges; unique period 600s. |
| 7.2a DataSource adapter | `4a237ef` | Behaviour + Edgar adapter + DataSources registry; normalize at boundary. |
| 7.2b `companies.source` | `887c3a3` | Migration + schema; sync via `company.source`. |
| 7.3 Extending doc | `a609142` | `docs/extending.md`. |

**Phase 7 complete.** **Next up**: Phase 6 (packaging & distribution), or Phase 8 quality items as time allows.
