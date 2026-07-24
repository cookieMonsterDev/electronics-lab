defmodule EquuleusWeb.ConversationSidebarHook do
  @moduledoc false
  # Bridges flash from `ConversationSidebar` (LiveComponent) to the parent LiveView.
  # LiveComponents share the parent process, so they `send(self(), ...)` and this
  # hook applies `put_flash/3` on the LiveView socket.

  import Phoenix.LiveView

  def on_mount(:default, _params, _session, socket) do
    {:cont,
     attach_hook(socket, :conversation_sidebar_flash, :handle_info, &handle_sidebar_info/2)}
  end

  defp handle_sidebar_info({:conversation_sidebar_flash, kind, msg}, socket) do
    {:halt, put_flash(socket, kind, msg)}
  end

  defp handle_sidebar_info(_other, socket), do: {:cont, socket}
end
