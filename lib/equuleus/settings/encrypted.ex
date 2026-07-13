defmodule Equuleus.Settings.Encrypted do
  @moduledoc """
  `Ecto.Type` used by `Equuleus.Settings.SecretSetting` to transparently
  encrypt/decrypt the `settings.value` column via `Equuleus.Vault`
  (AES-256-GCM, `cloak_ecto`).
  """

  use Cloak.Ecto.Binary, vault: Equuleus.Vault
end
