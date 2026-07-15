defmodule EquuleusWeb.Components.ProviderCard do
  @moduledoc """
  Generic, `config_spec/0`-driven AI provider card used by Settings and the
  onboarding wizard. Events (`save_provider`, `test_connection`) are emitted
  to the parent LiveView — no phx-target — so each host handles persistence.
  """
  use EquuleusWeb, :html

  alias Equuleus.Config

  attr :name, :string, required: true
  attr :module, :atom, required: true
  attr :spec, :list, required: true
  attr :capabilities, :list, required: true
  attr :test_result, :any, default: nil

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
          >
            Test connection
          </button>
          <.test_result_badge name={@name} result={@test_result} />
        </div>
      </form>
    </div>
    """
  end

  attr :field, :map, required: true
  attr :module, :atom, required: true
  attr :name, :string, required: true
  attr :field_values, :map, default: nil

  defp provider_field(assigns) do
    ~H"""
    <label class="fieldset mb-2 block">
      <span class="label mb-1">
        {@field.label}<span :if={@field.required} class="text-error">*</span>
      </span>
      <.provider_input
        field={@field}
        module={@module}
        name={@name}
        field_values={@field_values}
      />
    </label>
    """
  end

  attr :field, :map, required: true
  attr :module, :atom, required: true
  attr :name, :string, required: true
  attr :field_values, :map, default: nil

  defp provider_input(%{field: %{type: :secret}} = assigns) do
    configured? =
      provider_field_configured?(assigns.module, assigns.field.key, assigns.field_values)

    assigns = assign(assigns, :configured?, configured?)

    ~H"""
    <input
      type="password"
      id={"provider-#{@name}-#{@field.key}"}
      name={"field[#{@field.key}]"}
      value=""
      placeholder={if @configured?, do: "•••• (set)", else: ""}
      autocomplete="new-password"
      class="w-full input"
    />
    """
  end

  defp provider_input(%{field: %{type: :select}} = assigns) do
    assigns =
      assign(
        assigns,
        :current,
        provider_field_value(assigns.module, assigns.field.key, assigns.field_values)
      )

    ~H"""
    <select id={"provider-#{@name}-#{@field.key}"} name={"field[#{@field.key}]"} class="w-full select">
      <option :for={opt <- @field[:options] || []} value={opt} selected={opt == @current}>
        {opt}
      </option>
    </select>
    """
  end

  defp provider_input(assigns) do
    assigns =
      assign(
        assigns,
        :current,
        provider_field_value(assigns.module, assigns.field.key, assigns.field_values)
      )

    ~H"""
    <input
      type="text"
      id={"provider-#{@name}-#{@field.key}"}
      name={"field[#{@field.key}]"}
      value={@current}
      class="w-full input"
    />
    """
  end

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
