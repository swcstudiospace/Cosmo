defmodule CosmoHostWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use CosmoHostWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header class="navbar px-4 sm:px-6 lg:px-8">
      <div class="flex-1">
        <a href="/" class="flex-1 flex w-fit items-center gap-2">
          <img src={~p"/images/logo.svg"} width="36" />
          <span class="text-sm font-semibold">v{Application.spec(:phoenix, :vsn)}</span>
        </a>
      </div>
      <div class="flex-none">
        <ul class="flex px-1 space-x-4 items-center">
          <li>
            <a href="https://phoenixframework.org/" class="btn btn-ghost">Website</a>
          </li>
          <li>
            <a href="https://github.com/phoenixframework/phoenix">GitHub</a>
          </li>
          <li>
            <a href="https://phoenix.hexdocs.pm/overview.html" class="btn btn-primary">
              Get Started <span aria-hidden="true">&rarr;</span>
            </a>
          </li>
        </ul>
      </div>
    </header>

    <main class="px-4 py-20 sm:px-6 lg:px-8">
      <div class="mx-auto max-w-2xl space-y-4">
        {render_slot(@inner_block)}
      </div>
    </main>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  The console layout (Wave 6): the Cosmo console face's own
  chrome — brand, the console pages' navigation, and the flash group.
  The pages themselves are LiveViews over the host's live surfaces;
  this layout is deliberately self-styled (the tree has no asset
  pipeline; `app.css` carries the console styles).
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :active, :atom, default: nil, doc: "the current console page"
  attr :inner_content, :any, required: true, doc: "the rendered page (LiveView layout assign)"

  def console(assigns) do
    ~H"""
    <div class="cx-shell">
      <header class="cx-header">
        <div class="cx-brand">
          <span class="cx-brand-mark">Ω</span>
          <span class="cx-brand-name">Cosmo</span>
          <span class="cx-brand-sub">console · rust + phoenix host</span>
        </div>
        <nav class="cx-nav">
          <.cx_nav_link href="/console/chat" active={@active == :chat}>Chat</.cx_nav_link>
          <.cx_nav_link href="/console" active={@active == :continuum}>Continuum</.cx_nav_link>
          <.cx_nav_link href="/console/connections" active={@active == :connections}>
            Connections
          </.cx_nav_link>
          <.cx_nav_link href="/console/harness" active={@active == :harness}>Harness</.cx_nav_link>
          <.cx_nav_link href="/console/agents" active={@active == :agents}>Agents</.cx_nav_link>
          <.cx_nav_link href="/console/approvals" active={@active == :approvals}>
            Approvals
          </.cx_nav_link>
          <.cx_nav_link href="/console/board" active={@active == :board}>Board</.cx_nav_link>
          <.cx_nav_link href="/console/telemetry" active={@active == :telemetry}>
            Telemetry
          </.cx_nav_link>
        </nav>
      </header>

      <main class="cx-main">
        {@inner_content}
      </main>

      <.flash_group flash={@flash} />
    </div>
    """
  end

  attr :href, :string, required: true
  attr :active, :boolean, default: false
  slot :inner_block, required: true

  defp cx_nav_link(assigns) do
    ~H"""
    <a href={@href} class={["cx-nav-link", @active && "cx-nav-active"]}>
      {render_slot(@inner_block)}
    </a>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />
    </div>
    """
  end
end
