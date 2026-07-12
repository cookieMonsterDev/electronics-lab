defmodule Equuleus.LLM.Backend.Anthropic do
  @moduledoc """
  Chat backend for the Anthropic Messages API (raw HTTP via `Req` — there is
  no official Elixir SDK).

  Configured under `config :equuleus, Equuleus.LLM.Backend.Anthropic` with
  `:base_url`, `:default_model`, `:max_tokens`, `:api_key` (from
  `ANTHROPIC_API_KEY`, never checked into the repo), and optional
  `:req_options` (merged into every request; used in tests to inject a
  `Req.Test` plug).

  Anthropic has no embeddings endpoint, so `embed/2` always errors —
  embeddings come from a local backend instead (see `Equuleus.LLM.Backend.Ollama`).
  """

  @behaviour Equuleus.LLM.Backend

  @anthropic_version "2023-06-01"
  @default_max_tokens 16_000

  @impl true
  def chat(messages, opts \\ []) do
    case api_key(opts) do
      nil ->
        {:error, :missing_api_key}

      api_key ->
        opts
        |> request(api_key)
        |> Req.post(url: "/v1/messages", json: build_body(messages, opts))
        |> handle_chat_response()
    end
  end

  @impl true
  def stream_chat(_messages, _tools, _opts, _pid) do
    {:error, :not_implemented}
  end

  @impl true
  def embed(_texts, _opts \\ []) do
    {:error, :not_supported}
  end

  defp build_body(messages, opts) do
    %{
      model: Keyword.get(opts, :model, Keyword.fetch!(config(), :default_model)),
      max_tokens:
        Keyword.get(opts, :max_tokens, Keyword.get(config(), :max_tokens, @default_max_tokens)),
      messages: messages,
      thinking: %{type: "adaptive"}
    }
    |> maybe_put_system(opts[:system])
    |> maybe_put_tools(opts[:tools])
  end

  defp maybe_put_system(body, nil), do: body

  defp maybe_put_system(body, system) do
    Map.put(body, :system, [%{type: "text", text: system, cache_control: %{type: "ephemeral"}}])
  end

  defp maybe_put_tools(body, nil), do: body
  defp maybe_put_tools(body, tools), do: Map.put(body, :tools, tools)

  defp handle_chat_response({:ok, %Req.Response{status: 200, body: body}}) do
    {:ok, normalize_chat(body)}
  end

  defp handle_chat_response({:ok, %Req.Response{status: status, body: body}}) do
    {:error, {:http_error, status, body}}
  end

  defp handle_chat_response({:error, reason}), do: {:error, reason}

  defp normalize_chat(%{"content" => content, "stop_reason" => stop_reason, "usage" => usage}) do
    %{
      content: extract_text(content),
      tool_calls: extract_tool_calls(content),
      stop_reason: normalize_stop_reason(stop_reason),
      input_tokens: usage["input_tokens"],
      output_tokens: usage["output_tokens"]
    }
  end

  defp extract_text(content) do
    case Enum.filter(content, &(&1["type"] == "text")) do
      [] -> nil
      blocks -> Enum.map_join(blocks, "", & &1["text"])
    end
  end

  defp extract_tool_calls(content) do
    content
    |> Enum.filter(&(&1["type"] == "tool_use"))
    |> Enum.map(fn block -> %{id: block["id"], name: block["name"], input: block["input"]} end)
  end

  defp normalize_stop_reason("end_turn"), do: :end_turn
  defp normalize_stop_reason("tool_use"), do: :tool_use
  defp normalize_stop_reason("max_tokens"), do: :max_tokens
  defp normalize_stop_reason("pause_turn"), do: :pause_turn
  defp normalize_stop_reason("refusal"), do: :refusal
  defp normalize_stop_reason(_other), do: :error

  defp request(opts, api_key) do
    Req.new(
      [
        base_url: base_url(opts),
        headers: [
          {"x-api-key", api_key},
          {"anthropic-version", @anthropic_version}
        ]
      ] ++ req_options(opts)
    )
  end

  defp base_url(opts), do: Keyword.get(opts, :base_url, Keyword.get(config(), :base_url))
  defp api_key(opts), do: Keyword.get(opts, :api_key, Keyword.get(config(), :api_key))

  defp req_options(opts),
    do: Keyword.get(opts, :req_options, Keyword.get(config(), :req_options, []))

  defp config, do: Application.get_env(:equuleus, __MODULE__, [])
end
