defmodule Equuleus.Repo do
  use Ecto.Repo,
    otp_app: :equuleus,
    adapter: Ecto.Adapters.SQLite3
end
