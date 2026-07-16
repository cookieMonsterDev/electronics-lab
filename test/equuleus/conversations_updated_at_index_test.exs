defmodule Equuleus.ConversationsUpdatedAtIndexTest do
  @moduledoc """
  Verifies the composite index from
  `AddConversationsUpdatedAtIndex` is present for
  `Chat.list_conversations/0`'s `ORDER BY updated_at DESC, id DESC`.
  """
  use Equuleus.DataCase, async: false

  test "conversations has an index on (updated_at, id)" do
    {:ok, %{rows: rows}} =
      Ecto.Adapters.SQL.query(
        Repo,
        """
        SELECT name FROM sqlite_master
        WHERE type = 'index'
          AND tbl_name = 'conversations'
          AND sql LIKE '%updated_at%'
          AND sql LIKE '%id%'
        """,
        []
      )

    assert rows != [], "expected an index on conversations(updated_at, id)"
  end
end
