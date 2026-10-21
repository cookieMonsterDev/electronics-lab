defmodule EquuleusWeb.Components.ProviderCard do
  @moduledoc """
  Generic, `config_spec/0`-driven AI provider card used by Settings and the
  onboarding wizard. Events (`save_provider`, `test_connection`) are emitted
  to the parent LiveView — no phx-target — so each host handles persistence.

  Connection tests run off the LiveView process: hosts assign `test_results`
  (map) and `testing_backends` (MapSet), call `start_connection_test/2` from
  their `test_connection` handler and route
  `handle_async({:test_connection, backend}, result, socket)` to
  `put_connection_test_result/3`.
  """
  use EquuleusWeb, :html

  import Phoenix.LiveView, only: [put_flash: 3, start_async: 3]

  alias Equuleus.Config
  alias Equuleus.LLM

  @doc "Probes `backend` asynchronously and marks it as testing until the result lands."
  def start_connection_test(socket, backend) do
    case LLM.backend_module(backend) do
      {:ok, module} ->
        socket
        |> update(:testing_backends, &MapSet.put(&1, backend))
        |> start_async({:test_connection, backend}, fn -> module.test_connection([]) end)

      {:error, :unknown_backend} ->
        put_flash(socket, :error, "Unknown backend: #{backend}")
    end
  end

  @doc "Stores a finished (or crashed) connection test's result for `backend`."
  def put_connection_test_result(socket, backend, async_result) do
    result =
      case async_result do
        {:ok, result} -> result
        {:exit, reason} -> {:error, reason}
      end

    socket
    |> update(:test_results, &Map.put(&1, backend, result))
    |> update(:testing_backends, &MapSet.delete(&1, backend))
  end

  attr :name, :string, required: true
  attr :module, :atom, required: true
  attr :spec, :list, required: true
  attr :capabilities, :list, required: true
  attr :test_result, :any, default: nil
  attr :testing, :boolean, default: false

  attr :field_values, :map,
    default: nil,
    doc: "optional string-keyed map of current field values; falls back to Config when nil"

  def provider_card(assigns) do
    ~H"""
    <div id={"provider-card-#{@name}"} class="rounded-box border border-base-200 bg-base-100 p-4">
      <div class="flex items-center justify-between gap-3">
        <h3 class="font-semibold capitalize">{@name}</h3>
        <div class="flex gap-1">
          <span :for={cap <- @capabilities} class="badge badge-sm badge-ghost">{cap}</span>
        </div>
      </div>

      <form
        id={"provider-form-#{@name}"}
        phx-submit="save_provider"
        class="mt-3 space-y-1"
      >
        <input type="hidden" name="backend" value={@name} />
        <.provider_field
          :for={field <- @spec}
          field={field}
          module={@module}
          name={@name}
          field_values={@field_values}
        />

        <div class="mt-2 flex items-center gap-3">
          <.button id={"save-provider-#{@name}"}>Save</.button>
          <button
            type="button"
            id={"test-connection-#{@name}"}
            class="btn btn-sm"
            phx-click="test_connection"
            phx-value-backend={@name}
            phx-disable-with="Testing…"
            disabled={@testing}
          >
            {if @testing, do: "Testing…", else: "Test connection"}
          </button>
          <.loading_indicator :if={@testing} id={"test-pending-#{@name}"} label="Checking…" />
          <.test_result_badge :if={!@testing} name={@name} result={@test_result} />
        </div>
      </form>
    </div>
    """
  end

  attr :field, :map, required: true
  attr :module, :atom, required: true
  attr :name, :string, required: true
  attr :field_values, :map, default: nil

  defp provider_field(%{field: %{type: :secret}} = assigns) do
    configured? =
      provider_field_configured?(assigns.module, assigns.field.key, assigns.field_values)

    assigns = assign(assigns, :configured?, configured?)

    ~H"""
    <.input
      type="password"
      id={"provider-#{@name}-#{@field.key}"}
      name={"field[#{@field.key}]"}
      label={field_label(@field)}
      value=""
      placeholder={if @configured?, do: "•••• (set)", else: ""}
      autocomplete="new-password"
    />
    """
  end

  defp provider_field(%{field: %{type: :select}} = assigns) do
    assigns =
      assign(
        assigns,
        :current,
        provider_field_value(assigns.module, assigns.field.key, assigns.field_values)
      )

    ~H"""
    <.input
      type="select"
      id={"provider-#{@name}-#{@field.key}"}
      name={"field[#{@field.key}]"}
      label={field_label(@field)}
      value={@current}
      options={@field[:options] || []}
    />
    """
  end

  defp provider_field(assigns) do
    assigns =
      assign(
        assigns,
        :current,
        provider_field_value(assigns.module, assigns.field.key, assigns.field_values)
      )

    ~H"""
    <.input
      type="text"
      id={"provider-#{@name}-#{@field.key}"}
      name={"field[#{@field.key}]"}
      label={field_label(@field)}
      value={@current}
      required={@field.required}
    />
    """
  end

  defp field_label(%{required: true, label: label}), do: label <> " *"
  defp field_label(%{label: label}), do: label

  defp provider_field_value(module, key, nil) do
    case Config.get(module, key) do
      nil -> ""
      value -> to_string(value)
    end
  end

  defp provider_field_value(_module, key, field_values) when is_map(field_values) do
    case Map.get(field_values, to_string(key)) || Map.get(field_values, key) do
      nil -> ""
      value -> to_string(value)
    end
  end

  defp provider_field_configured?(module, key, nil), do: !is_nil(Config.get(module, key))

  defp provider_field_configured?(_module, key, field_values) when is_map(field_values) do
    value = Map.get(field_values, to_string(key)) || Map.get(field_values, key)
    value not in [nil, ""]
  end

  attr :name, :string, required: true
  attr :result, :any, required: true

  defp test_result_badge(%{result: nil} = assigns), do: ~H""

  defp test_result_badge(%{result: {:ok, info}} = assigns) do
    assigns = assign(assigns, :title, inspect(info))

    ~H"""
    <span
      id={"test-result-#{@name}"}
      class="badge badge-success gap-1"
      title={@title}
      data-result="ok"
    >
      <.icon name="hero-check-circle" class="size-3" /> Connected
    </span>
    """
  end

  defp test_result_badge(%{result: {:error, reason}} = assigns) do
    assigns = assign(assigns, :reason, EquuleusWeb.LLMErrorMessage.format(reason))

    ~H"""
    <span
      id={"test-result-#{@name}"}
      class="inline-flex max-w-md items-start gap-1 text-sm text-error"
      data-result="error"
      title={@reason}
    >
      <.icon name="hero-x-circle" class="mt-0.5 size-3 shrink-0" />
      <span class="min-w-0 break-words">{@reason}</span>
    </span>
    """
  end
end
