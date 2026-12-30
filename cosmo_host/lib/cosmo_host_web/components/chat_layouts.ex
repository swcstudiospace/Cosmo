defmodule CosmoHostWeb.ChatLayouts do
  @moduledoc """
  The layout of the chat at `/console/chat`: a full-window shell that owns
  its own chrome instead of the console header. Styled by
  `priv/static/assets/css/chat.css`; the `CcShell` hook handles the sidebar
  and theme toggles.
  """
  use CosmoHostWeb, :html

  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :inner_content, :any, required: true, doc: "the rendered page (LiveView layout assign)"

  @spec chat(map()) :: Phoenix.LiveView.Rendered.t()
  def chat(assigns) do
    ~H"""
    <div id="cc-app" class="cc-app" phx-hook="CcShell">
      {@inner_content}
      <Layouts.flash_group flash={@flash} />
    </div>
    """
  end
end
