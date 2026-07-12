defmodule Equuleus.Workers.RefreshTickerCache do
  @moduledoc """
  Refreshes `Equuleus.Companies.TickerCache` from SEC's bulk ticker map.
  Scheduled weekly via Oban Cron; also invoked on demand if the cache is
  ever empty when a search comes in.
  """

  use Oban.Worker, queue: :sync, max_attempts: 3

  alias Equuleus.Companies.TickerCache

  @impl true
  def perform(_job), do: TickerCache.refresh()
end
