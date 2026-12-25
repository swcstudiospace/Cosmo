defmodule CosmoHostWeb.OpsController do
  use CosmoHostWeb, :controller

  alias CosmoHost.{Metrics, Readiness}

  @doc "Public: status words only; 503 while a dependency is down."
  def ready(conn, _params) do
    report = Readiness.report()

    conn
    |> put_status(if report.ready, do: 200, else: 503)
    |> json(report)
  end

  @doc "Operator only: Prometheus text."
  def metrics(conn, _params) do
    conn
    |> put_resp_content_type("text/plain; version=0.0.4")
    |> send_resp(200, Metrics.render())
  end
end
