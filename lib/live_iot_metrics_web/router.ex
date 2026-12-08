defmodule LiveMetricsWeb.Router do
  use LiveMetricsWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {LiveMetricsWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", LiveMetricsWeb do
    pipe_through :browser

    live "/", DashboardLive
    live "/devices", DevicesLive
    live "/devices/setup", DeviceSetupLive
    live "/devices/sync", DeviceSyncLive
    live "/recipes", RecipesLive
    live "/recipes/new", RecipeFormLive, :new
    live "/recipes/:id/edit", RecipeFormLive, :edit
    live "/recipe-batch/:id", RecipeBatchLive
    live "/areas/:area_id/quality-check", QualityCheckLive, :new
    live "/quality-check/:id", QualityCheckLive, :show
  end

  # Other scopes may use custom stacks.
  # scope "/api", LiveMetricsWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:live_iot_metrics, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: LiveMetricsWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
