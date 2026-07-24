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
        "text-sm leading-relaxed break-words",
        @role == :user &&
          "ml-auto w-fit max-w-[min(85%,36rem)] rounded-2xl bg-base-300/70 px-3.5 py-2",
        @role == :assistant &&
          "max-w-[min(100%,42rem)] leading-7 [&_p+_p]:mt-4 [&_ul]:mt-3 [&_ul]:list-disc [&_ul]:space-y-2.5 [&_ul]:pl-5 [&_ol]:mt-3 [&_ol]:list-decimal [&_ol]:space-y-2.5 [&_ol]:pl-5 [&_li]:marker:text-accent [&_ul+_p]:mt-4 [&_ol+_p]:mt-4 [&_p+_ul]:mt-3 [&_p+_ol]:mt-3",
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
      class={["max-w-[min(100%,42rem)] px-0 py-1 text-sm", @class]}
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
        "max-w-[min(100%,48rem)] rounded-2xl border border-error/30 bg-error/10 px-4 py-3 text-sm text-error",
        @class
      ]}
      data-role="error"
      role="alert"
    >
      <div class="flex items-start gap-2">
        <.icon name="hero-exclamation-circle" class="mt-0.5 size-5 shrink-0" />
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
        "w-fit rounded-full bg-base-200/60 px-3 py-1.5 text-xs italic text-base-content/60",
        @class
      ]}
      data-role="tool"
    >
      {render_slot(@inner_block)}
    </div>
    """
  end
end
