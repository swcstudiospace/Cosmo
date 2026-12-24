defmodule CosmoHostWeb.PageController do
  use CosmoHostWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
