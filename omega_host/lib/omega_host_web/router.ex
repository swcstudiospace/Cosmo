defmodule OmegaHostWeb.Router do
  use OmegaHostWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {OmegaHostWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", OmegaHostWeb do
    pipe_through :api

    get "/health", HealthController, :index

    # The continuum surface (Wave 3): receipts, scenario driving,
    # on-demand reconciliation, node reads and the held/gated board.
    post "/continuum/seed-receipt", ContinuumController, :seed_receipt
    post "/continuum/drive", ContinuumController, :drive
    post "/continuum/reconcile", ContinuumController, :reconcile
    get "/continuum/node", ContinuumController, :node
    get "/continuum/board", ContinuumController, :board

    # The five connections (Wave 4): status, live probes (each
    # recorded in the continuum), and the supervision kill proof.
    get "/connections", ConnectionController, :index
    post "/connections/probe", ConnectionController, :probe
    post "/connections/kill", ConnectionController, :kill
  end

  scope "/", OmegaHostWeb do
    pipe_through :browser

    get "/", PageController, :home
  end
end
