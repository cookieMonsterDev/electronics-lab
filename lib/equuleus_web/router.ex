defmodule EquuleusWeb.Router do
  use EquuleusWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {EquuleusWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", EquuleusWeb do
    pipe_through :browser

    live_session :default, on_mount: [EquuleusWeb.ConversationSidebarHook] do
      live "/", ChatLive, :new
      live "/conversations/:id", ChatLive, :show
      live "/companies", CompaniesLive
      live "/companies/:id", CompanyLive
      live "/materials", MaterialsLive
      live "/materials/:id", MaterialLive
      live "/settings", SettingsLive
      live "/welcome", OnboardingLive
    end
  end

  # Other scopes may use custom stacks.
  # scope "/api", EquuleusWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard in development
  if Application.compile_env(:equuleus, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: EquuleusWeb.Telemetry
    end
  end
end
