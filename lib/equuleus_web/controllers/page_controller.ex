defmodule EquuleusWeb.PageController do
  use EquuleusWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
