defmodule EquuleusWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use EquuleusWeb, :html

  alias Equuleus.Chat
  alias EquuleusWeb.Components.ConversationSidebar

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc "App-level fallback for the `@meta_description` assign."
  def default_meta_description do
    "Equuleus tracks public companies via SEC EDGAR and answers research questions with a citation-backed chat agent."
  end

  @doc """
  Renders your app layout as a full-height left sidebar shell.

  ## Examples

      <Layouts.app flash={@flash} active_tab={:companies}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :active_tab, :atom,
    default: nil,
    doc: "which primary nav item to highlight (:chat, :companies, :materials, :settings)"

  attr :chat_nav_path, :string,
    default: nil,
    doc: """
    Target for the Chat item in the pages menu. Pass an assign from ChatLive so HEEx
    change-tracking re-renders when remembrance changes; other pages
    leave this nil and resolve from Settings on each mount.
    """

  attr :main_class, :any,
    default: "overflow-auto px-4 py-4 sm:px-6 lg:px-8",
    doc: "classes for the main content region (ChatLive passes flush layout)"

  attr :active_conversation_id, :integer,
    default: nil,
    doc: "Conversation currently open in ChatLive (highlights the matching sidebar row)"

  slot :inner_block, required: true

  def app(assigns) do
    assigns = assign(assigns, :chat_nav_path, assigns.chat_nav_path || chat_nav_path())

    ~H"""
    <a
      href="#main-content"
      class="sr-only focus:fixed focus:left-4 focus:top-4 focus:z-[100] focus:m-0 focus:inline-flex focus:h-auto focus:w-auto focus:overflow-visible focus:whitespace-normal focus:rounded-md focus:bg-base-100 focus:px-3 focus:py-2 focus:text-sm focus:shadow-lg focus:ring-2 focus:ring-primary"
    >
      Skip to main content
    </a>

    <div class="drawer lg:drawer-open">
      <input id="app-drawer" type="checkbox" class="drawer-toggle" />

      <div class="drawer-content flex h-dvh min-h-0 flex-col overflow-hidden bg-base-200">
        <div class="flex items-center gap-2 border-b border-base-300 bg-base-100 px-3 py-2 lg:hidden">
          <label
            for="app-drawer"
            class="btn btn-ghost btn-square btn-sm text-base-content"
            aria-label="Open navigation"
          >
            <.icon name="lucide-panel-left" class="size-5" />
          </label>
          <.link navigate={~p"/"} class="flex items-center gap-2 text-primary">
            <.logo class="size-6" />
            <span class="text-lg font-semibold tracking-tight">Equuleus</span>
          </.link>
        </div>

        <div class="app-sidebar-collapsed-chrome shrink-0">
          <div class="app-sidebar-collapsed-chrome-inner">
            <div class="flex items-center gap-2 border-b border-base-300 bg-base-100 px-3 py-2">
              <button
                type="button"
                class="btn btn-ghost btn-square btn-sm text-base-content"
                phx-click={JS.dispatch("phx:set-sidebar")}
                data-phx-sidebar="expanded"
                aria-label="Expand sidebar"
              >
                <.icon name="lucide-panel-left" class="size-5" />
              </button>
              <.link navigate={~p"/"} class="flex items-center gap-2 text-primary">
                <.logo class="size-6" />
                <span class="text-lg font-semibold tracking-tight">Equuleus</span>
              </.link>
            </div>
          </div>
        </div>

        <main id="main-content" class={["flex min-h-0 flex-1 flex-col", @main_class]}>
          {render_slot(@inner_block)}
        </main>
      </div>

      <div class="drawer-side z-40">
        <label for="app-drawer" aria-label="Close navigation" class="drawer-overlay"></label>
        <aside
          class="flex h-full w-64 flex-col border-r border-base-300 bg-base-100 text-base-content"
          aria-label="Application"
        >
          <div class="flex items-center gap-1 px-2 py-2">
            <button
              type="button"
              class="btn btn-ghost btn-square btn-sm shrink-0 text-base-content"
              phx-click={
                JS.dispatch("phx:set-sidebar")
                |> JS.remove_attribute("checked", to: "#app-drawer")
              }
              data-phx-sidebar="collapsed"
              aria-label="Collapse sidebar"
              id="sidebar-collapse"
            >
              <.icon name="lucide-panel-left" class="size-5" />
            </button>

            <.link
              navigate={~p"/"}
              class="flex min-w-0 flex-1 items-center justify-center gap-2 text-primary"
            >
              <.logo class="size-6 shrink-0" />
              <span class="truncate text-lg font-semibold tracking-tight">Equuleus</span>
            </.link>

            <div class="dropdown dropdown-end shrink-0">
              <button
                type="button"
                tabindex="0"
                class="btn btn-ghost btn-square btn-sm text-base-content"
                aria-label="Open pages menu"
                aria-haspopup="menu"
                id="pages-menu"
              >
                <.icon name="lucide-menu" class="size-5" />
              </button>
              <div
                tabindex="0"
                class="dropdown-content z-50 mt-1 w-56 rounded-box border border-base-300 bg-base-100 p-1 shadow-lg"
                role="menu"
                aria-label="Pages"
              >
                <.menu_link
                  navigate={@chat_nav_path}
                  active={@active_tab == :chat}
                  id="menu-chat"
                  icon="lucide-message-square"
                >
                  Chat
                </.menu_link>
                <.menu_link
                  navigate={~p"/companies"}
                  active={@active_tab == :companies}
                  id="menu-companies"
                  icon="lucide-building-2"
                >
                  Companies
                </.menu_link>
                <.menu_link
                  navigate={~p"/materials"}
                  active={@active_tab == :materials}
                  id="menu-materials"
                  icon="lucide-file-text"
                >
                  Materials
                </.menu_link>
                <.menu_link
                  navigate={~p"/settings"}
                  active={@active_tab == :settings}
                  id="menu-settings"
                  icon="lucide-settings"
                >
                  Settings
                </.menu_link>
                <div class="my-1 border-t border-base-300" role="separator"></div>
                <div class="px-1 py-1.5">
                  <p class="mb-1.5 px-2 text-xs font-medium text-base-content/50">Theme</p>
                  <.theme_toggle />
                </div>
              </div>
            </div>
          </div>

          <div class="px-2">
            <.link
              navigate={~p"/"}
              id="new-conversation"
              phx-click={JS.remove_attribute("checked", to: "#app-drawer")}
              class="btn btn-primary mb-2 h-9 min-h-0 w-full shrink-0 text-sm font-semibold"
            >
              New Chat
            </.link>
          </div>

          <div class="flex min-h-0 flex-1 flex-col px-2">
            <.live_component
              module={ConversationSidebar}
              id="conversation-sidebar"
              active_conversation_id={@active_conversation_id}
              use_patch={@active_tab == :chat}
            />
          </div>
        </aside>
      </div>
    </div>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  Minimal shell for the first-run onboarding wizard — brand + flash only,
  no primary nav (the wizard is one composition, not a dashboard).
  """
  attr :flash, :map, required: true

  attr :show_exit, :boolean,
    default: false,
    doc: "offer an \"Exit setup\" link (when re-running an already completed setup)"

  slot :inner_block, required: true

  def onboarding(assigns) do
    ~H"""
    <div class="flex min-h-dvh flex-col bg-base-200">
      <header class="flex items-center justify-between border-b border-base-300 bg-base-100 px-4 py-3 sm:px-6 lg:px-8">
        <.link navigate={~p"/"} class="flex w-fit items-center gap-2 text-primary">
          <.logo class="size-8" />
          <span class="text-lg font-semibold tracking-tight">Equuleus</span>
        </.link>
        <div class="flex items-center gap-2">
          <.link
            :if={@show_exit}
            id="onboarding-exit"
            navigate={~p"/"}
            class="btn btn-ghost btn-sm"
          >
            Exit setup
          </.link>
          <div class="w-36"><.theme_toggle /></div>
        </div>
      </header>

      <main id="main-content" class="flex-1 px-4 py-8 sm:px-6 lg:px-8">
        <div class="mx-auto max-w-2xl space-y-4">
          {render_slot(@inner_block)}
        </div>
      </main>
    </div>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  Renders the app logo inline (rather than via `<img>`) so its `currentColor`
  fill follows the surrounding text color across the light/dark theme, the
  same way the `<.icon>` heroicons do. See `priv/static/images/logo.svg` for
  the source asset this is copied from.
  """
  attr :class, :any, default: "size-8"

  def logo(assigns) do
    ~H"""
    <svg viewBox="0 0 500 500" fill="currentColor" xmlns="http://www.w3.org/2000/svg" class={@class}>
      <path d="M339.75,175.154c0,0,23.837,57.891,0,112.862c-23.203,53.508-84.161,95.349-70.052,114.321c-10.703-24.323,57.403-41.351,92.915-97.295C386.876,266.821,381.586,203.855,339.75,175.154z" />
      <path d="M380.614,241.801c0,0,19.945,63.241-71.998,121.132c-8.271,6.324-13.622,11.189-18.973,21.891c16.054-22.864,51.565-19.945,85.618-68.593C409.315,267.584,380.614,241.801,380.614,241.801z" />
      <path d="M311.271,132.986c6.918-1.448,17.191-1.904,24.587,5.196c-15.081-28.215-47.675-30.648-47.675-30.648s11.675-0.486,19.459,0.486c-19.693-13.699-45.032-10.822-50.831-9.935c0.399-8.488-0.296-22.107-6.735-34.985c-10.378-20.756-15.567-3.892-15.567-3.892s-4.865,10.379-6.486,20.432c-0.113,0.7-0.217,1.347-0.315,1.953c-1.938-6.596-6.774-15.324-18.819-19.465c6.486,4.865,12.324,19.134,12.324,19.134s-11.675-13.296-32.107-5.513c5.283-0.264,5.618,11.731,5.56,16.193c-0.016,0.007-0.031,0.013-0.046,0.021c-13.945-28.54-19.783-35.35-22.054-34.702c-2.27,0.648-15.567,35.999-1.946,59.35c-14.918,20.756-18.161,32.756-28.54,36c6.607-0.281,12.781-2.879,17.663-5.731c15.208-11.344,23.85-33.833,23.85-33.833c0.587,7.639-6.81,24.86-22.287,33.711c-6.062,6.503-12.364,16.573-8.848,28.23c3.567-11.351,9.081-14.594,9.081-14.594s-11.027,11.999-6.162,24.973c4.865,12.973,9.081,33.404,9.081,33.404s-8.433,39.567-7.784,54.485c-11.999,24.648-22.053,41.189-1.621,58.054c3.568,18.485,6.811,22.378,14.27,22.378l1.134,0.001c29.258,9.752,39.48-35.683,40.729-41.869c0.045-0.231,0.091-0.463,0.135-0.697c0,0-0.045,0.249-0.135,0.697c-6.64,34.333-21.884,52.74-40.729,41.869c0,0,0.973,9.486,18,7.297c17.027-2.188,21.405-34.297,27.485-46.701c6.081-12.406,21.648-27.729,28.458-49.134c3.247-2.797,6.67-5.268,10.021-8.183c35.447-49.313,12.356-132.408,12.356-132.408c21.467,69.569,4.494,109.244-2.43,121.429c-27.115,50.9-109.465,177.677-32.597,213.265c-23.349-59.833,83.715-113.336,106.334-183.385C358.129,213.798,335.775,155.743,311.271,132.986z M242.211,67.643c8.56,5.095,8.069,28.969,7.686,36.579l-0.254,0.264c-0.404-6.786-2.048-28.141-6.944-32.221c-5.352,14.594-2.919,35.999,3.405,43.295C235.609,107.437,234.185,82.724,242.211,67.643z M220.077,132.831c11.189-13.135,8.271-22.864,8.271-22.864c9.243,23.836-34.54,35.999-35.026,61.295C183.592,157.641,208.889,145.965,220.077,132.831z M183.592,86.129c-0.73,9.243-11.676,19.945-11.676,19.945s7.784-14.594,9.243-18.729c1.459-4.135-6.567-16.783-6.567-16.783s-4.378,9.243-5.108,18.486c-1.216-7.783,4.135-25.54,4.135-25.54S184.321,76.886,183.592,86.129z M208.564,96.507c0,0-6.486,35.351-38.593,58.702C183.267,143.857,203.699,114.669,208.564,96.507z M160.241,298.232c4.865-17.027,19.459-104.106,19.459-104.106S173.862,261.747,160.241,298.232z M180.186,312.826c-8.027,5.107-7.297,18.485,1.216,25.782c-15.567-3.892-14.108-33.08-3.648-36.484c10.459-3.406,16.783,10.702,16.783,10.702S188.213,307.718,180.186,312.826z M204.997,284.124c-2.676,14.594-1.946,47.675-9.244,53.27c8.756-26.757,2.19-40.864,8.027-58.377c5.838-17.514,34.54-60.566,34.54-60.566S207.672,269.53,204.997,284.124z M222.834,188.126c0,0,0.616-2.648,1.994-5.48c1.603,2.306,4.269,3.818,7.289,3.818c4.744,0,8.606-3.722,8.855-8.405c1.058,0.706,1.645,1.31,1.645,1.31S240.347,191.694,222.834,188.126z M235.307,175.432c1.406-0.786,3.027-0.568,3.616,0.487c0.59,1.056-0.072,2.549-1.48,3.335c-1.407,0.786-3.026,0.568-3.616-0.488C233.236,177.711,233.899,176.218,235.307,175.432z M219.348,173.694c13.621-13.622,23.593-15.81,31.62-7.297C234.672,160.56,219.348,173.694,219.348,173.694z M225.915,449.038c-29.675-45.728-0.487-110.916,66.646-174.644C292.561,274.395,194.294,375.094,225.915,449.038z M299.373,307.474c-47.575,53.8-67.621,102.16-67.621,102.16s8.557-44.652,58.377-101.186c58.733-66.646,31.154-131.151,22.011-148.319c-0.844-1.501-1.694-2.981-2.551-4.433c0,0,1.016,1.55,2.551,4.433C333.35,197.855,349.434,250.863,299.373,307.474z" />
    </svg>
    """
  end

  # Reopens the last viewed thread when one is remembered; otherwise the
  # empty composer. "New chat" clears the remembrance so this falls back to `/`.
  defp chat_nav_path do
    case Chat.remembered_conversation_id() do
      nil -> ~p"/"
      id -> ~p"/conversations/#{id}"
    end
  end

  attr :navigate, :string, required: true
  attr :active, :boolean, default: false
  attr :id, :string, required: true
  attr :icon, :string, default: nil
  slot :inner_block, required: true

  defp menu_link(assigns) do
    ~H"""
    <.link
      navigate={@navigate}
      id={@id}
      role="menuitem"
      aria-current={if(@active, do: "page")}
      phx-click={JS.remove_attribute("checked", to: "#app-drawer")}
      class={[
        "flex min-h-10 items-center gap-2.5 rounded-lg px-3 py-2 text-sm font-medium transition-colors",
        "hover:bg-base-content/10 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/40",
        @active && "bg-primary/10 text-primary",
        !@active && "text-base-content"
      ]}
    >
      <.icon :if={@icon} name={@icon} class="size-4 shrink-0" />
      <span class="truncate">{render_slot(@inner_block)}</span>
    </.link>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div
      class="relative flex w-full flex-row items-center rounded-full border border-base-300 bg-base-200"
      role="group"
      aria-label="Color theme"
    >
      <div class="absolute left-0 h-full w-1/3 rounded-full border border-base-200 bg-base-100 brightness-200 transition-[left] [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 [[data-theme-source=system]_&]:!left-0" />

      <button
        type="button"
        class="flex w-1/3 cursor-pointer items-center justify-center p-2.5 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/40 focus-visible:ring-inset rounded-full"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
        aria-label="System theme"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        type="button"
        class="flex w-1/3 cursor-pointer items-center justify-center p-2.5 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/40 focus-visible:ring-inset rounded-full"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
        aria-label="Light theme"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        type="button"
        class="flex w-1/3 cursor-pointer items-center justify-center p-2.5 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/40 focus-visible:ring-inset rounded-full"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
        aria-label="Dark theme"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
