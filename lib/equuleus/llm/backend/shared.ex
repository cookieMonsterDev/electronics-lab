defmodule Equuleus.LLM.Backend.Shared do
  @moduledoc """
  Shared helpers for `Equuleus.LLM.Backend` implementations — response
  handling, request building, and config resolution that used to be
  copy-pasted across Anthropic/OpenAI/Gemini/Ollama.

  Config lookups return `{:error, :missing_config}` instead of raising, so
  callers can honour the behaviour's `{:error, term()}` contract.
  """

  alias Equuleus.HttpUtils

  # Keep in sync with (or above) `Equuleus.Chat.Agent`'s stream timeout so
  # Finch's 15s-per-chunk default doesn't abort adaptive-thinking / long
  # local-model streams mid-generation.
  @receive_timeout :timer.minutes(10)

  @doc "Default `Req` `receive_timeout` for chat/embed/stream requests."
  @spec receive_timeout() :: pos_integer()
  def receive_timeout, do: @receive_timeout

  @doc "Attaches `:tools` to a request body when the list is non-empty."
  @spec maybe_put_tools(map(), [map()] | nil) :: map()
  def maybe_put_tools(body, tools) when tools in [nil, []], do: body
  def maybe_put_tools(body, tools), do: Map.put(body, :tools, tools)

  @doc """
  Maps a `Req.post/2` (or similar) result through `normalize_fun`.

  `normalize_fun.(body)` may return a normalized chat map, or
  `{:error, reason}` (decode failure, unexpected shape, …). Non-200 bodies
  are truncated via `HttpUtils.truncate_body/1`.
  """
  @spec handle_chat_response(
          {:ok, Req.Response.t()} | {:error, term()},
          (term() -> map() | {:error, term()})
        ) :: {:ok, map()} | {:error, term()}
  def handle_chat_response({:ok, %Req.Response{status: 200, body: body}}, normalize_fun) do
    case normalize_fun.(body) do
      {:error, _reason} = error -> error
      normalized -> {:ok, normalized}
    end
  end

  def handle_chat_response({:ok, %Req.Response{status: status, body: body}}, _normalize_fun) do
    {:error, {:http_error, status, HttpUtils.truncate_body(body)}}
  end

  def handle_chat_response({:error, reason}, _normalize_fun), do: {:error, reason}

  @doc """
  Maps an embeddings `Req` result through `extract_fun`.

  `extract_fun.(body)` returns `{:ok, embeddings}` on the provider's happy
  shape, or `:error` for an unexpected 200 body (reported as
  `{:unexpected_response, body}`).
  """
  @spec handle_embed_response(
          {:ok, Req.Response.t()} | {:error, term()},
          (term() -> {:ok, [[float()]]} | :error)
        ) :: {:ok, [[float()]]} | {:error, term()}
  def handle_embed_response({:ok, %Req.Response{status: 200, body: body}}, extract_fun) do
    case extract_fun.(body) do
      {:ok, embeddings} -> {:ok, embeddings}
      :error -> unexpected_response(body)
    end
  end

  def handle_embed_response({:ok, %Req.Response{status: status, body: body}}, _extract_fun) do
    {:error, {:http_error, status, HttpUtils.truncate_body(body)}}
  end

  def handle_embed_response({:error, reason}, _extract_fun), do: {:error, reason}

  @doc "Error tuple for a 200 response whose body didn't match any known shape."
  @spec unexpected_response(term()) :: {:error, {:unexpected_response, term()}}
  def unexpected_response(body),
    do: {:error, {:unexpected_response, HttpUtils.truncate_body(body)}}

  @doc """
  Shared stop-reason rule: a non-empty `tool_calls` list always wins as
  `:tool_use`; otherwise `map_fun.(finish_reason)` decides.
  """
  @spec stop_reason([term()], term(), (term() -> atom())) :: atom()
  def stop_reason([_ | _], _finish_reason, _map_fun), do: :tool_use
  def stop_reason([], finish_reason, map_fun), do: map_fun.(finish_reason)

  @doc "Resolves `:api_key` from `opts` or config; `nil` becomes `{:error, :missing_api_key}`."
  @spec require_api_key(module(), keyword()) ::
          {:ok, String.t()} | {:error, :missing_api_key}
  def require_api_key(module, opts) do
    case Keyword.get_lazy(opts, :api_key, fn -> Equuleus.Config.get(module, :api_key) end) do
      nil -> {:error, :missing_api_key}
      key -> {:ok, key}
    end
  end

  @doc """
  Resolves the chat model: `opts[:model]`, then config `:chat_model`, then
  legacy `:default_model` (Anthropic migration alias).
  """
  @spec chat_model(module(), keyword()) :: {:ok, String.t()} | {:error, :missing_config}
  def chat_model(module, opts) do
    case Keyword.fetch(opts, :model) do
      {:ok, nil} ->
        {:error, :missing_config}

      {:ok, value} ->
        {:ok, value}

      :error ->
        case Equuleus.Config.get(module, :chat_model) ||
               Equuleus.Config.get(module, :default_model) do
          nil -> {:error, :missing_config}
          value -> {:ok, value}
        end
    end
  end

  @doc "Resolves `:base_url` from `opts` or config."
  @spec base_url(module(), keyword()) :: {:ok, String.t()} | {:error, :missing_config}
  def base_url(module, opts), do: fetch_required(opts, :base_url, module, :base_url)

  @doc "Resolves `:embed_model` from `opts` or config."
  @spec embed_model(module(), keyword()) :: {:ok, String.t()} | {:error, :missing_config}
  def embed_model(module, opts), do: fetch_required(opts, :embed_model, module, :embed_model)

  @doc "Delegates to `Equuleus.Config.req_options/2`."
  @spec req_options(module(), keyword()) :: keyword()
  def req_options(module, opts), do: Equuleus.Config.req_options(module, opts)

  @doc """
  Builds a `Req` struct with `base_url`, the shared `receive_timeout`, any
  `extra` options (headers, availability-check overrides, …), then the
  module's configured `:req_options`.
  """
  @spec new_request(module(), keyword(), keyword()) ::
          {:ok, Req.Request.t()} | {:error, :missing_config}
  def new_request(module, opts, extra \\ []) do
    with {:ok, base_url} <- base_url(module, opts) do
      req_opts =
        [base_url: base_url, receive_timeout: @receive_timeout]
        |> Keyword.merge(extra)
        |> Keyword.merge(req_options(module, opts))

      {:ok, Req.new(req_opts)}
    end
  end

  @doc """
  Shared "Test connection" ping: one minimal `chat/2` call. `message` is
  provider-shaped (`content` vs Gemini `parts`).
  """
  @spec test_chat_connection(module(), keyword(), map()) :: {:ok, map()} | {:error, term()}
  def test_chat_connection(backend, opts, message) do
    case backend.chat([message], Keyword.put_new(opts, :max_tokens, 1)) do
      {:ok, _response} -> {:ok, %{}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "The `tool_use` blocks of a persisted assistant message, ignoring any other block types."
  @spec tool_use_blocks(Equuleus.LLM.Backend.history_message()) :: [map()]
  def tool_use_blocks(%{content_blocks: blocks}) when is_list(blocks),
    do: Enum.filter(blocks, &(&1["type"] == "tool_use"))

  def tool_use_blocks(_message), do: []

  @doc """
  The `tool_result` block of a persisted `:tool` message. One is always
  persisted per message, but a malformed row falls back to an empty block
  rather than crashing the whole turn.
  """
  @spec tool_result_block(Equuleus.LLM.Backend.history_message()) :: map()
  def tool_result_block(%{content_blocks: [block | _]}), do: block
  def tool_result_block(_message), do: %{}

  @doc "OpenAI-style `function` tool definitions (shared by OpenAI and Ollama)."
  @spec function_tools([Equuleus.LLM.Backend.tool_def()]) :: [map()]
  def function_tools(tools) do
    Enum.map(tools, fn tool ->
      %{
        type: "function",
        function: %{name: tool.name, description: tool.description, parameters: tool.parameters}
      }
    end)
  end

  defp fetch_required(opts, opt_key, module, config_key) do
    case Keyword.fetch(opts, opt_key) do
      {:ok, nil} ->
        {:error, :missing_config}

      {:ok, value} ->
        {:ok, value}

      :error ->
        case Equuleus.Config.get(module, config_key) do
          nil -> {:error, :missing_config}
          value -> {:ok, value}
        end
    end
  end
end
