defmodule Equuleus.Vault do
  @moduledoc """
  `Cloak.Ecto.Vault` used to encrypt secret settings at rest (see
  `Equuleus.Settings.Encrypted` / `Equuleus.Settings.SecretSetting`).

  The AES-256-GCM key is supplied via `config :equuleus, Equuleus.Vault,
  key: <<...32 bytes...>>` and read here in `init/1`, which runs when this
  GenServer starts (i.e. at application boot, not at compile time):

    * In `:dev`/`:prod`, `config/runtime.exs` derives the key at *runtime*
      from the bootstrap file's `secret_key_base` (`Equuleus.Bootstrap`) via
      `:crypto.hash(:sha256, secret_key_base)` — 32 bytes, right for
      AES-256-GCM. This ties secret encryption to the same per-install
      secret already used to sign/encrypt session cookies, with no extra
      file or user-facing setup.
    * In `:test`, `config/test.exs` sets a fixed, hardcoded 32-byte key
      (same spirit as that file's fixed `secret_key_base` for the Endpoint)
      so tests never touch `Equuleus.Bootstrap` (which deliberately doesn't
      run in `:test`) and stay fully deterministic.
  """

  use Cloak.Vault, otp_app: :equuleus

  @impl GenServer
  def init(config) do
    key = Keyword.fetch!(config, :key)

    config =
      Keyword.put(config, :ciphers, default: {Cloak.Ciphers.AES.GCM, tag: "AES.GCM.V1", key: key})

    {:ok, config}
  end
end
