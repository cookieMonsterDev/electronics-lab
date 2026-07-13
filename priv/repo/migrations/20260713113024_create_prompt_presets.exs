defmodule Equuleus.Repo.Migrations.CreatePromptPresets do
  use Ecto.Migration

  # Copied verbatim from `Equuleus.Chat.Agent.@system_prompt` at the time
  # this migration was written — it becomes the seeded "Financial research"
  # preset's content below, so existing behavior is unchanged when nothing
  # else is configured. Not aliased to the module itself: migrations must
  # stay runnable against whatever that module looks like in the future.
  @financial_research_prompt """
  You are Equuleus, a financial research assistant grounded in the user's
  local knowledge base of tracked companies' SEC filings and financial
  facts. Prefer tool data over your own memory: call get_financials for
  exact numbers and search_knowledge_base for qualitative filing text, and
  say plainly when data is missing or stale rather than guessing. Cite
  search_knowledge_base results with [source:N] markers. You provide
  analysis and information, not investment advice or a recommendation to
  buy or sell — say so if asked to make one.
  """

  def change do
    create table(:prompt_presets) do
      add :name, :string, null: false
      add :description, :string
      add :content, :text, null: false
      add :is_default, :boolean, null: false, default: false

      timestamps()
    end

    # DB-level backstop for the "only one default" invariant that
    # `Equuleus.Chat.set_default_prompt_preset/1` maintains transactionally —
    # a partial index over just the true rows means at most one can exist
    # regardless of how it's written.
    create unique_index(:prompt_presets, [:is_default],
             where: "is_default",
             name: :prompt_presets_only_one_default
           )

    # `create table`/`create index` above are only queued, not executed,
    # until a `flush/0` or the end of `change/0` — the seed insert below
    # needs the table to actually exist first.
    flush()

    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    # A plain (schema-less) table name means `insert_all/3` has no field
    # types to dump against, so booleans must be given as the raw SQLite
    # storage representation (0/1) rather than `true`/`false` — passing the
    # Elixir boolean here inserts the literal string "true", which then
    # blows up loading it back as `:boolean`.
    repo().insert_all("prompt_presets", [
      %{
        name: "Financial research",
        description:
          "The built-in assistant persona: cites the local knowledge base and avoids investment advice.",
        content: @financial_research_prompt,
        is_default: 1,
        inserted_at: now,
        updated_at: now
      }
    ])
  end
end
