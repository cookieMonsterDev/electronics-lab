defmodule EquuleusWeb.ChatComponents do
  @moduledoc """
  Chat-thread UI primitives shared by `EquuleusWeb.ChatLive`.
  """
  use Phoenix.Component

  import EquuleusWeb.CoreComponents

  @doc """
  Renders a chat bubble for user, assistant, tool, thinking, or error roles.
  """
  attr :id, :string, required: true
  attr :role, :atom, required: true, values: [:user, :assistant, :tool, :thinking, :error]
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def chat_message(%{role: :thinking} = assigns) do
    ~H"""
    <.chat_thinking id={@id} class={@class} />
    """
  end

  def chat_message(%{role: :error} = assigns) do
    ~H"""
    <.chat_error id={@id} class={@class}>
      {render_slot(@inner_block)}
    </.chat_error>
    """
  end

  def chat_message(%{role: :tool} = assigns) do
    ~H"""
    <.tool_use_pill id={@id} class={@class}>
      {render_slot(@inner_block)}
    </.tool_use_pill>
    """
  end

  def chat_message(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "rounded-box px-4 py-2 max-w-3xl text-sm leading-relaxed prose prose-sm",
        @role == :user && "bg-primary/10 ml-auto",
        @role == :assistant && "bg-base-200",
        @class
      ]}
      data-role={@role}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc """
  Thinking / waiting indicator shown before the first assistant token.
  """
  attr :id, :string, required: true
  attr :label, :string, default: "Thinking…"
  attr :class, :any, default: nil

  def chat_thinking(assigns) do
    ~H"""
    <div
      id={@id}
      class={["rounded-box bg-base-200 px-4 py-3 max-w-3xl text-sm", @class]}
      data-role="thinking"
      role="status"
      aria-live="polite"
      aria-label={@label}
    >
      <div class="flex items-center gap-3 text-base-content/60">
        <span class="inline-flex items-center gap-1" aria-hidden="true">
          <span class="equuleus-thinking-dot size-1.5 rounded-full bg-base-content/50" />
          <span class="equuleus-thinking-dot size-1.5 rounded-full bg-base-content/50" />
          <span class="equuleus-thinking-dot size-1.5 rounded-full bg-base-content/50" />
        </span>
        <span>{@label}</span>
      </div>
    </div>
    """
  end

  @doc """
  Inline error message shown in the chat thread when the agent fails.
  """
  attr :id, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def chat_error(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "rounded-box border border-error/30 bg-error/10 px-4 py-3 max-w-3xl text-sm text-error",
        @class
      ]}
      data-role="error"
      role="alert"
    >
      <div class="flex items-start gap-2">
        <.icon name="hero-exclamation-circle" class="size-5 shrink-0 mt-0.5" />
        <div>{render_slot(@inner_block)}</div>
      </div>
    </div>
    """
  end

  @doc """
  Compact pill for intermediate tool-use indicators.
  """
  attr :id, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def tool_use_pill(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "rounded-box bg-base-200/50 px-3 py-1.5 text-xs italic text-base-content/60 max-w-none",
        @class
      ]}
      data-role="tool"
    >
      {render_slot(@inner_block)}
    </div>
    """
  end
end
