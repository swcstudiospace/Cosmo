defmodule OmegaHostWeb.PageController do
  use OmegaHostWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
