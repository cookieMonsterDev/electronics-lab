defmodule Equuleus.LLM.Backend.Ollama do
  @moduledoc """
  Chat and embeddings backend for a local Ollama server.

  Configured under `config :equuleus, Equuleus.LLM.Backend.Ollama` with
  `:base_url`, `:chat_model`, `:embed_model`, and optional `:req_options`
  (merged into every request; used in tests to inject a `Req.Test` plug).
  """

  @behaviour Equuleus.LLM.Backend

  @impl true
  def chat(messages, opts \\ []) do
    body = %{model: model(opts), messages: messages, stream: false}
    body = maybe_put_tools(body, opts[:tools])

    opts
    |> request()
    |> Req.post(url: "/api/chat", json: body)
    |> handle_chat_response()
  end

  @impl true
  def stream_chat(_messages, _tools, _opts, _pid) do
    {:error, :not_implemented}
  end

  @impl true
  def embed(texts, opts \\ []) do
    body = %{model: embed_model(opts), input: texts}

    opts
    |> request()
    |> Req.post(url: "/api/embed", json: body)
    |> handle_embed_response()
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

  defp handle_embed_response(
         {:ok, %Req.Response{status: 200, body: %{"embeddings" => embeddings}}}
       ) do
    {:ok, embeddings}
  end

  defp handle_embed_response({:ok, %Req.Response{status: status, body: body}}) do
    {:error, {:http_error, status, body}}
  end

  defp handle_embed_response({:error, reason}), do: {:error, reason}

  defp normalize_chat(%{"message" => message} = body) do
    tool_calls = normalize_tool_calls(message["tool_calls"])

    %{
      content: message["content"],
      tool_calls: tool_calls,
      stop_reason: normalize_stop_reason(tool_calls, body["done_reason"]),
      input_tokens: body["prompt_eval_count"],
      output_tokens: body["eval_count"]
    }
  end

  defp normalize_tool_calls(nil), do: []

  defp normalize_tool_calls(calls) do
    Enum.map(calls, fn %{"function" => %{"name" => name, "arguments" => input}} ->
      %{id: nil, name: name, input: input}
    end)
  end

  defp normalize_stop_reason([_ | _], _done_reason), do: :tool_use
  defp normalize_stop_reason([], "length"), do: :max_tokens
  defp normalize_stop_reason([], _done_reason), do: :end_turn

  defp request(opts) do
    Req.new([base_url: base_url(opts)] ++ req_options(opts))
  end

  defp base_url(opts), do: Keyword.get(opts, :base_url, Keyword.fetch!(config(), :base_url))
  defp model(opts), do: Keyword.get(opts, :model, Keyword.fetch!(config(), :chat_model))

  defp embed_model(opts),
    do: Keyword.get(opts, :embed_model, Keyword.fetch!(config(), :embed_model))

  defp req_options(opts),
    do: Keyword.get(opts, :req_options, Keyword.get(config(), :req_options, []))

  defp config, do: Application.get_env(:equuleus, __MODULE__, [])
end
