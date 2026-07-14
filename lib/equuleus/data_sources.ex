defmodule Equuleus.DataSources do
  @moduledoc """
  Registry of `Equuleus.DataSource` adapters — mirrors `Equuleus.LLM`'s
  `@backends` map so callers resolve a source by name without caring which
  HTTP client sits behind it.
  """

  @sources %{
    "edgar" => Equuleus.DataSource.Edgar
  }

  @doc "Registered source names (e.g. for a future adapter picker)."
  def source_names, do: Map.keys(@sources)

  @doc """
  Resolves a source name to its module, or `{:error, :unknown_source}`.
  """
  def source_module(name) when is_binary(name) do
    case Map.fetch(@sources, name) do
      {:ok, module} -> {:ok, module}
      :error -> {:error, :unknown_source}
    end
  end

  def source_module(name) when is_atom(name), do: source_module(Atom.to_string(name))

  @doc "The default data source for new companies when none is chosen."
  def default_source, do: "edgar"

  @doc """
  Resolves `name` (defaulting via `default_source/0`) to a module; raises on
  an unknown name so sync paths fail loudly rather than silently no-op.
  """
  def fetch!(name \\ default_source()) do
    case source_module(name) do
      {:ok, module} -> module
      {:error, :unknown_source} -> raise ArgumentError, "unknown data source: #{inspect(name)}"
    end
  end
end
