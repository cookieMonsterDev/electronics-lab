#!/usr/bin/env bash
# Seeds NVIDIA for Playwright smoke when SEC ticker search is unavailable.
# Uses the same MIX_ENV as a normal `mix phx.server` (dev).
set -euo pipefail
cd "$(dirname "$0")/.."

export EQUULEUS_UI_MODE=web

mix run -e '
alias Equuleus.Companies

case Companies.get_by_ticker("NVDA") do
  nil ->
    {:ok, company} =
      Companies.create_company(%{
        cik: "0001045810",
        ticker: "NVDA",
        name: "NVIDIA CORP",
        exchange: "Nasdaq"
      })

    IO.puts("Seeded company id=#{company.id} ticker=NVDA")

  company ->
    IO.puts("Company already present id=#{company.id} ticker=#{company.ticker}")
end
'
