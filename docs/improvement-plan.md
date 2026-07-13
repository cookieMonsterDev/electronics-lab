# Equuleus — Refactoring & Improvement Plan

_Last updated: 2026-07-13. Covers the items from `docs/tech-debt.md` plus refactors and improvements identified during a full codebase review._

Equuleus is a Phoenix 1.8 / LiveView financial-research assistant: it tracks companies via SEC EDGAR, ingests filings and reading materials into a local RAG knowledge base (SQLite + `sqlite-vec`), and answers questions through a tool-using chat agent (Anthropic or local Ollama). ~5,600 lines of Elixir, strong test coverage (30 test files), clean architecture overall. The plan below is ordered so that foundational refactors land before the features that depend on them.

Legend: **[TD-n]** = item _n_ from `tech-debt.md`; **[NEW]** = suggested during the review. Effort: S (< half a day), M (half–2 days), L (2+ days).

---

## Phase 0 — Hygiene & quick wins

Small, independent, zero-risk. Do these first (or fold into any PR).

### 0.1 Add MIT license — [TD-7] (S)
- Add `LICENSE` with the standard MIT text (copyright Mykhailo Toporkov, 2026).
- Add a "License" section to the README and `licenses: ["MIT"]` in `mix.exs` project metadata.

### 0.2 Fix the `docs*` .gitignore pattern — [NEW] (S)
- The last line of `.gitignore` is `docs*`, which ignores the entire `docs/` directory (this plan and `tech-debt.md` are currently untracked!) and would also ignore any file starting with "docs" anywhere in the tree.
- If ignoring docs was unintentional: delete the line and commit `docs/`. If intentional for some sub-artifact, narrow to that specific path.
- Also: delete the stale `erl_crash.dump` (6.6 MB, leftover from a past BEAM crash; already gitignored) and resolve the staged deletion of `AGENTS.md` (`git status` shows ` D AGENTS.md`).

### 0.3 Real README — [NEW] (S–M)
Current README is Phoenix boilerplate. It should describe:
- What the app does (1 paragraph + screenshot).
- Prerequisites: Elixir/OTP versions, **`pdftotext` (poppler)** — `materials/text_extractor.ex:24` shells out to it and this is documented nowhere — and Ollama (models `qwen3`, `nomic-embed-text`) for local chat/embeddings.
- Environment variables: `ANTHROPIC_API_KEY`, `OLLAMA_BASE_URL`, `OLLAMA_CHAT_MODEL`, `OLLAMA_EMBED_MODEL`.
- Architecture sketch: contexts, Oban queues (`sync`, `ingest`, `embed`), data flow (company → EDGAR sync → RAG → chat tools).
- Note the SEC fair-access rate limiting (`Edgar.RateLimiter`, ~10 req/s).

### 0.4 Browser tab titles & meta descriptions — [TD-4] (S)
- `components/layouts/root.html.heex:7`: `<.live_title suffix=" · Phoenix Framework">` is still boilerplate → change to `default="Equuleus"` and either drop the suffix or use `suffix=" · Equuleus"` with page-specific titles first.
- All five LiveViews already set `page_title` (good) — audit the strings for consistency (`"Chat"`, company name, material title, etc.).
- Add `<meta name="description" ...>` to `root.html.heex`. Since content is dynamic, support an optional `@meta_description` assign with a sensible app-level default; set per-view where it adds value (e.g. company pages). Optionally add basic OpenGraph tags (`og:title`, `og:site_name`, `og:description`).

### 0.5 Center the navigation, transparent buttons — [TD-5] (S)
- `components/layouts/layouts.ex` (`app/1`): nav (`<ul id="main-nav">`) currently sits in the right-side `flex-none` block. Restructure the navbar into three zones (daisyUI `navbar-start` / `navbar-center` / `navbar-end`): brand left, nav links center, theme toggle right.
- `nav_link/1`: replace `btn btn-ghost btn-sm` + `btn-active` with transparent-background links — no fill at rest, subtle transparent hover (e.g. `hover:bg-base-content/10`), and `text-primary` (no background) when the tab is active.
- Update `test/equuleus_web/live/nav_test.exs` assertions accordingly.

### 0.6 CI pipeline — [NEW] (S–M)
- Add `.github/workflows/ci.yml` running the existing `mix precommit` alias (`compile --warnings-as-errors`, `deps.unlock --unused`, `format --check-formatted`, `test`) on push/PR. SQLite means no DB service container is needed — this is nearly free.
- Optional add-ons: dependency caching, `mix deps.audit` / `mix hex.audit`, and coverage reporting (`excoveralls` or `mix test --cover`).

---

## Phase 1 — Foundational refactors

These reduce duplication and risk, and unblock Phases 2–3.

### 1.1 Shared config helper — [NEW] (S)
- The `defp config, do: Application.get_env(:equuleus, __MODULE__, [])` + `req_options`/`base_url`/`api_key` boilerplate is copy-pasted across 5 modules (`llm.ex`, `edgar.ex`, `scraper.ex`, both LLM backends).
- Extract a tiny `Equuleus.Config` helper (or `use`-able macro) providing `get(module, key, default)` and per-module Req option merging.
- **Design it with a DB override layer in mind** — Phase 2's Settings page needs "DB setting if present, else app config, else default" resolution. Building that precedence into the helper now makes 2.2 a drop-in.

### 1.2 Data-source adapter pattern — [TD-3] (L)
Today EDGAR specifics leak across four modules: `edgar.ex` (hardcoded `data.sec.gov`/`www.sec.gov` URLs), `companies.ex:168` (archive URL template), `financials.ex` (`companyfacts` JSON shape), `workers/company_sync.ex` (form names `10-K`/`10-Q`, `primary_doc_url`). There is no abstraction for "a place company data comes from".

Proposed design:
- Define `Equuleus.DataSource` behaviour with callbacks along the lines of:
  - `lookup_identifier(ticker_or_name)` → source-native ID (EDGAR: CIK)
  - `fetch_profile(id)` → normalized company profile map
  - `fetch_filings(id)` → normalized filing list (form, date, doc URL)
  - `fetch_financials(id)` → normalized facts (tag, unit, period, value)
  - `filing_document_url(filing)` → URL for full-text ingestion
  - `source_name/0`, `capabilities/0` (not every source will support financial facts)
- Move all SEC specifics into `Equuleus.DataSource.Edgar` (wrapping the existing `Edgar` client + `RateLimiter`); keep normalization at the adapter boundary so `Companies`, `Financials`, and `CompanySync` operate only on normalized shapes.
- Add a `source` field (string, default `"edgar"`) to `companies` (+ migration), and a registry (`%{"edgar" => Equuleus.DataSource.Edgar}`) mirroring the pattern already used in `Equuleus.LLM.@backends`.
- UI: adapter picker in the "Add company" flow on `CompaniesLive` (a select; hidden or defaulted while only one adapter exists).
- Migration path: pure refactor first (behaviour + Edgar adapter, tests green), then the schema/UI change. A second adapter (e.g. a manual/CSV source or another registry) validates the abstraction later.

### 1.3 Supervise the agent and streaming tasks — [NEW] (M)
- `chat/agent.ex:46` runs the agent loop via bare `Task.start` (unsupervised, unlinked) — a crash mid-loop is silently lost and the UI hangs on "thinking". Both LLM backends do the same for `run_stream`.
- Add a `Task.Supervisor` (e.g. `Equuleus.TaskSupervisor`) to the application tree and use `Task.Supervisor.start_child/2`; on abnormal termination, notify the LiveView (monitor from the caller or trap in the task wrapper) so the UI can show an error instead of stalling.
- Also honor the existing 2-minute stream timeout by cancelling the supervised task rather than abandoning it.

### 1.4 Error-handling hardening — [NEW] (M)
Known crash points on malformed input:
- `chat_live.ex:29` / `:300`: `String.to_integer/1` on user-supplied params — `/conversations/abc` 500s instead of 404. Use `Integer.parse/1` + graceful fallback (and the same for citation markers).
- `llm.ex:24`: `Map.fetch!` on unknown backend name raises — return `{:error, :unknown_backend}` and surface it in the UI (matters more once backends are user-configurable in Phase 2).
- `agent.ex:165`: `[block] = message.content_blocks` crashes on multi-block messages — pattern-match defensively.
- `anthropic.ex` / `ollama.ex`: `Jason.decode!` on provider payloads — decode defensively at the trust boundary and map failures to `{:llm_stream_error, ...}`.
- Sweep for other bang-calls on external data while in there.

### 1.5 Deduplicate the LLM backends & context helpers — [NEW] (M, optional)
- `drain/1`, response handling, and stream-buffer parsing are near-identical between `anthropic.ex` and `ollama.ex` → extract `Equuleus.LLM.SSE` (or `StreamParser`) shared helpers. This directly lowers the cost of adding OpenAI/Gemini backends (Phase 2), both of which also stream over SSE/NDJSON.
- `to_date/1` and the `@insert_batch_size 500` batching logic are duplicated in `companies.ex`, `financials.ex`, `rag.ex` → extract a small shared module.

---

## Phase 2 — LLM settings & providers

### 2.1 New LLM backends: OpenAI & Gemini — [TD-2 part 1] (L)
The `Equuleus.LLM.Backend` behaviour (`chat/2`, `stream_chat/4`, `embed/2`) already fits both providers; each is a new ~250-line module patterned on the existing two (raw HTTP via Req — neither has an official Elixir SDK).

| Provider | Chat | Streaming | Embeddings | Auth |
|---|---|---|---|---|
| Anthropic (existing) | `POST /v1/messages` | SSE | ❌ (not offered) | `x-api-key` header |
| Ollama (existing) | `POST /api/chat` | NDJSON | ✅ `/api/embed` | none (local) |
| OpenAI (new) | `POST /v1/chat/completions`¹ | SSE | ✅ `/v1/embeddings` (`text-embedding-3-small/-large`) | `Authorization: Bearer` |
| Gemini (new) | `models/{m}:generateContent` | `:streamGenerateContent` (SSE) | ✅ `:embedContent` | `x-goog-api-key` header |

¹ OpenAI recommends the newer Responses API for new projects, but Chat Completions remains the stable, widely-compatible choice and maps 1:1 onto the existing `Backend` behaviour (messages in / message out, tool calls). Start there; the adapter boundary makes a later swap cheap. Verify current model names at implementation time.

Implementation notes:
- Tool calling: `chat/agent.ex` already translates the neutral tool specs from `chat/tools.ex` per-backend (`to_backend_message/2`) — add OpenAI (`tools: [%{type: "function", function: ...}]`) and Gemini (`functionDeclarations`) translations there.
- Normalize `stop_reason` values to the existing atom set (`:end_turn | :tool_use | :max_tokens | :refusal | :error`).
- Now that three providers support embeddings, make `embed_backend` a real setting (see 2.2) instead of hardcoded Ollama — but keep the invariant documented in `rag.ex`: **changing the embedding model/provider invalidates stored vectors** (dimension and space differ), so switching must trigger (or at least warn about) re-embedding.
- Tests mirror `test/equuleus/llm_test.exs` + the existing backend tests using `Req.Test` plugs.
- Extend `llm/pricing.ex` (see 4.1) with entries for the new providers' models.

### 2.2 Settings page with DB-backed provider config — [TD-2 part 2] (L)
- **Schema**: `settings` table — simplest robust shape is one row per provider: `provider` (unique), `enabled`, `api_key` (encrypted at rest via `Cloak.Ecto`/`cloak_ecto`, or at minimum redacted from logs and inspect), `base_url`, `chat_model`, `embed_model`, plus a singleton `active_provider` setting (enforces "only one model active at a time" from the wishlist). Alternative: a generic key/value settings table; the per-provider row is easier to validate and render.
- **Context**: `Equuleus.Settings` with an ETS- or `:persistent_term`-backed cache (settings are read on every LLM call; don't hit SQLite each time). Resolution order (built into the Phase 1.1 config helper): DB setting → app config → default.
- **LiveView**: `SettingsLive` at `/settings` (+ nav entry):
  - One card per provider (Ollama, Anthropic, OpenAI, Gemini): enable toggle, API key input (masked, write-only — never render the stored key back), base URL, model pickers.
  - Radio/select for the single **active chat provider**; separate select for **embedding provider** (with the re-embedding warning from 2.1).
  - **"Test connection" button** per provider — fires a minimal request (`/api/tags` for Ollama, a 1-token chat for the others) and shows ✓/✗ with the error.
  - **Setup guide per provider** (wishlist: "some guide about how to connect") — a collapsible section per card: where to create the API key (console.anthropic.com / platform.openai.com / aistudio.google.com), how to install & pull Ollama models, expected costs/pricing pointers.
- **Wiring**: `Equuleus.LLM.default_backend/0`, `default_model/1`, and both backends' `config/0` read through `Equuleus.Settings`. Conversations keep their per-conversation `backend` field; the setting controls the default for new conversations.
- Depends on: 1.1 (config helper), 2.1 (backends to configure).

### 2.3 System-prompt / scenario management — [TD-6] (M)
The plumbing half already exists: `conversation.system_prompt_override` and the hardcoded `@system_prompt` in `chat/agent.ex`.
- Add a `prompt_presets` table: `name`, `description`, `content`, `is_default`. Seed it with the current `@system_prompt` as the built-in "Financial research" scenario.
- Manage presets on the Settings page (or a `/settings/prompts` tab): CRUD + set-default; textarea with the available tool names documented alongside.
- In `ChatLive`, a scenario picker when starting a new conversation (writes the preset content into `system_prompt_override`); default preset applies otherwise.
- This gives "base scenarios of the app" (wishlist wording) portably across local and external models, since the system prompt is sent per-request to every backend. (Actual model _fine-tuning/training_ is out of scope for an app like this — scenario prompts + RAG are the practical equivalent. If real fine-tuning is wanted later for Ollama models, that would be a separate Modelfile-based workflow.)

---

## Phase 3 — Features

### 3.1 "Update data" button — [TD-1] (M)
- `CompaniesLive`: an "Update data" button next to "Add company" that enqueues one `Workers.CompanySync` job per tracked company (`Oban.insert_all`). Add a `unique` option on the worker (e.g. unique by `company_id` for 10 minutes) so double-clicks and overlapping syncs don't stack — the `sync` queue's concurrency of 3 plus the EDGAR rate limiter handle the load.
- Progress: the sync worker already broadcasts per-company PubSub progress — subscribe in `CompaniesLive` and show per-row status (syncing/done/error) plus a "last synced at" column (add `last_synced_at` to `companies` if not derivable).
- Per-company "refresh" action on `CompanyLive` for single-company updates is a cheap addition.
- (After 1.2 lands, this goes through the adapter automatically.)

---

## Phase 4 — Ongoing quality improvements (as-time-allows)

### 4.1 Pricing table — [NEW] (S)
`llm/pricing.ex` has exactly one entry (`claude-opus-4-8`); every other model silently shows no cost. Extend with entries for all configured models across providers, and make the "unknown model" case explicit in the UI ("cost unavailable") rather than silent. Consider moving rates into config or DB so updates don't need a deploy.

### 4.2 Split the large LiveViews — [NEW] (M–L, incremental)
`chat_live.ex` (511), `materials_live.ex` (490), `company_live.ex` (391), `companies_live.ex` (348) each mix template, event handling, and domain glue. Highest value: extract from `ChatLive` the upload handling, citation linkification, and token/cost display into function components / small modules. Do this opportunistically when touching each view, not as a big-bang rewrite.

### 4.3 `documents.source_id` integrity — [NEW] (M)
`documents.source_id` is intentionally not a real FK (polymorphic source: filing vs material), and cleanup relies on every delete path remembering `delete_source_document`. Options: (a) periodic Oban janitor job deleting orphaned documents/chunks, (b) split into two nullable FK columns (`filing_id`, `material_id`) with `on_delete: :delete_all`, (c) at minimum a `mix` task to detect orphans. Option (b) is the structural fix.

### 4.4 Dependency & scaffolding cleanup — [NEW] (S)
- Remove `swoosh` + `lib/equuleus/mailer.ex` + the `/dev/mailbox` route (no email is ever sent), or keep deliberately if email is planned.
- Evaluate `dns_cluster` (single-node SQLite app — likely removable).
- Pin the unpinned deps: `ecto_sqlite3 ">= 0.0.0"` and `lazy_html ">= 0.1.0"` → proper `~>` constraints.

### 4.5 Test gaps & coverage — [NEW] (S–M)
- Add tests for `evals.ex` and the `equuleus.eval` mix task; broaden `llm_test.exs` dispatch coverage (unknown backend, once 1.4 makes it graceful).
- Add coverage tooling (`excoveralls`) and wire into CI (0.6).
- New work in Phases 1–3 lands with tests (backend contract tests for OpenAI/Gemini, settings resolution, adapter behaviour compliance).

---

## Suggested execution order & dependencies

```
Phase 0 (any order, immediately)
  0.1 LICENSE   0.2 gitignore/cleanup   0.3 README   0.4 titles/meta   0.5 nav   0.6 CI

Phase 1
  1.1 config helper ──► 2.2 settings page
  1.5 backend dedup ──► 2.1 new backends ──► 2.2
  1.2 adapter pattern ──► (3.1 benefits, not blocked)
  1.3 task supervision, 1.4 error hardening (independent)

Phase 2:  2.1 ──► 2.2 ──► 2.3
Phase 3:  3.1 (only soft-depends on 1.2)
Phase 4:  anytime, opportunistic
```

A reasonable first milestone: **Phase 0 entirely + 1.1 + 3.1** (visible user value fast), then the settings/provider track (1.5 → 2.1 → 2.2 → 2.3), then the adapter refactor (1.2) as its own focused effort.
