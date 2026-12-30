defmodule CosmoHostWeb.PageController do
  @moduledoc """
  The root of the public URL: the chat is the surface, so `/` leads there.
  """

  use CosmoHostWeb, :controller

  def home(conn, _params) do
    redirect(conn, to: ~p"/console/chat")
  end
end
