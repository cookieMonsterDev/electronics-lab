# Extending Equuleus

Equuleus is built so new capabilities plug in behind small registries and
behaviours rather than forking LiveViews. This document is the contract —
and the review checklist — for keeping new code on those seams.

---

## LLM provider

**Goal:** settings UI cards and chat/embed dispatch appear automatically.

1. Implement `Equuleus.LLM.Backend` in `lib/equuleus/llm/backend/<name>.ex`
   (`chat/2`, `stream_chat/4`, `embed/2`, `config_spec/0`, `capabilities/0`,
   `test_connection/1`).
2. Register it in `Equuleus.LLM`'s `@backends` map
   (`lib/equuleus/llm.ex`) under a string name.
3. Optionally add model rates in `lib/equuleus/llm/pricing.ex`.

Settings (`EquuleusWeb.SettingsLive` / `EquuleusWeb.Components.ProviderCard`)
and onboarding iterate `LLM.backend_names()` + `config_spec/0` — **do not**
hand-build a per-provider form. Persist overrides with
`Equuleus.Settings.put/put_secret` under
`Equuleus.Config.settings_key(module, key)`.

Checklist:

- [ ] Behaviour callbacks implemented; secrets use `:type => :secret`
- [ ] One `@backends` entry
- [ ] Req.Test coverage mirroring existing backend tests
- [ ] No new clauses in SettingsLive for this provider

---

## Data source

**Goal:** company sync / profile / filings / financials come from one
adapter, not EDGAR-shaped maps sprinkled through contexts.

1. Implement `Equuleus.DataSource` in `lib/equuleus/data_source/<name>.ex`
   (`source_name/0`, `capabilities/0`, `ingestible_forms/0`,
   `lookup_identifier/1`, `fetch_profile/1`, `fetch_filings/1`,
   `fetch_financials/1`, `filing_document_url/3`).
2. Register it in `Equuleus.DataSources`'s `@sources` map
   (`lib/equuleus/data_sources.ex`).
3. Companies store the adapter name in `companies.source` (default
   `"edgar"`). `Equuleus.Workers.CompanySync` resolves via
   `DataSources.fetch!(company.source)`.

Normalize at the adapter boundary. `Equuleus.Companies.sync_profile/3` and
`Equuleus.Financials.sync_facts/2` should see atom-keyed / list shapes, not
SEC camelCase. Keep HTTP clients (e.g. `Equuleus.Edgar`) under the adapter.

Checklist:

- [ ] Behaviour callbacks; no SEC field names leak into Companies/Financials
- [ ] One `@sources` entry; `Company.changeset` validates `:source` against
      `DataSources.source_names/0`
- [ ] Add-company UI: keep the adapter picker **hidden** until a second
      source exists; new companies still set `source:` explicitly if needed
- [ ] CompanySync / tests green without LiveView forks

Reference leak sites that should stay empty after a change:
`lib/equuleus/workers/company_sync.ex`, `lib/equuleus/companies.ex` (no
Archive URL templates), `lib/equuleus/financials.ex` (no companyfacts nesting).

---

## Chat tool

**Goal:** the agent can call a new capability with a JSON-Schema-ish
definition and an Elixir `execute/2`.

1. Append a tool map to `@tools` in `lib/equuleus/chat/tools.ex`
   (`name`, `description`, `input_schema`).
2. Add `execute("your_tool", input)` + a private implementation that calls
   contexts (`Companies`, `Financials`, `RAG`, …) — **not** LiveViews.
3. Confirm `Equuleus.Chat.Agent` already forwards `definitions/0` and
   `execute/2` (no agent changes unless the tool needs a new message shape).

Checklist:

- [ ] Tool is pure data + `execute/2`; no UI coupling
- [ ] Errors return `{:error, reason}` (or a JSON-serializable error map)
- [ ] Covered in `test/equuleus/chat/tools_test.exs`

---

## Material kind

**Goal:** a new uploaded / linked content type ingests into RAG.

1. Add the atom to `Equuleus.Materials.Material`'s `:kind` enum
   (`lib/equuleus/materials/material.ex`). Migration if the DB enum/check
   needs updating.
2. Extend `Equuleus.Materials.TextExtractor.do_extract/2` (or equivalent)
   for the file extension / URL shape.
3. Ensure `Equuleus.Workers.MaterialIngest` and `Equuleus.Materials` create
   flows accept the kind (usually via the existing changeset).

Checklist:

- [ ] Schema enum + extractor clause stay in sync
- [ ] Failure paths set `Material.status = :error` with an actionable message
- [ ] No special-case in MaterialsLive beyond kind picker options if any

---

## Prompt preset

**Goal:** a reusable system-prompt scenario — **pure data**, no new modules.

1. Insert via `Equuleus.Chat.create_prompt_preset/1` (Settings UI already
   has CRUD), or seed in a migration / release task.
2. Fields: `name`, `description`, `content`, optional `is_default`
   (`Equuleus.Chat.set_default_prompt_preset/1`).

Checklist:

- [ ] No code change required for a one-off preset
- [ ] Default preset uniqueness stays enforced (partial unique index +
      context helper)

---

## Review checklist (any PR)

- Prefer a new registry entry over a new LiveView template branch.
- Settings / onboarding cards must stay metadata-driven.
- External payloads (SEC, LLM APIs) are decoded/normalized at a trust
  boundary (`DataSource.*`, `LLM.Backend.*`), never mid-context.
- Desktop-only APIs (`Equuleus.Desktop.Dialog`, MenuBar) degrade cleanly
  when `Equuleus.Config.desktop?/0` is false.
