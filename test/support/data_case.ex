defmodule Equuleus.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  You may define functions here to be used as helpers in
  your tests.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use Equuleus.DataCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      use Oban.Testing, repo: Equuleus.Repo, engine: Oban.Engines.Lite

      alias Equuleus.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Equuleus.DataCase
      import Equuleus.AsyncHelpers
      import Equuleus.LLMStubs
    end
  end

  setup tags do
    Equuleus.DataCase.setup_sandbox(tags)
    Equuleus.DataCase.reset_settings_cache()
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Equuleus.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
  end

  @doc """
  Empties the `Equuleus.Settings` ETS cache now and again when the test
  exits. `Settings.put/2` writes through to that cache, which the SQL
  sandbox doesn't roll back, so without this a value written in one test
  would leak into later ones.
  """
  def reset_settings_cache do
    Equuleus.Settings.clear_cache()
    on_exit(&Equuleus.Settings.clear_cache/0)
  end

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
