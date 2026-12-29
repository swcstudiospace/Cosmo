defmodule CosmoHost.Lsp.Cache do
  @moduledoc """
  The LSP broker's ETS store (Cosmo LSP B1): diagnostics and the
  open-document mirror, owned by this one process so both tables
  survive any single server session's crash — the open set a session
  replays after a restart is read back from here.

    * `:cosmo_lsp_diagnostics` — one entry per
      `{workspace, server_id, uri, version}`: the diagnostics the
      server last published for exactly that document version,
      plus a `{workspace, server_id, uri}` pointer to the newest
      published version. Keying by version is the point: a caller
      asking for version N never receives version N-1's findings
      dressed as current. The workspace is part of the key because
      document versions are per workspace (the same file can be
      open under two roots at different versions). Only the newest
      version's entry is kept per document — a publish for a newer
      version prunes the superseded one, so the table holds one
      diagnostics list per open document, not one per version ever
      seen.

    * `:cosmo_lsp_documents` — one entry per
      `{workspace, server_id, uri}`: the broker's mirror of what the
      server was told (`version`, `text`) and the file stat the sync
      guard last saw (`mtime`, `size`), so an unchanged file is not
      re-sent and a restarted server is re-told exactly what it had.

  Reads and writes are plain ETS operations from the caller's
  process; this GenServer exists to own the tables and recreate
  them empty if it itself restarts.
  """

  use GenServer

  @diagnostics :cosmo_lsp_diagnostics
  @documents :cosmo_lsp_documents

  def start_link(_arg), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

  @impl true
  def init(:ok) do
    :ets.new(@diagnostics, [:named_table, :public, :set, read_concurrency: true])
    :ets.new(@documents, [:named_table, :public, :set, read_concurrency: true])
    {:ok, %{}}
  end

  # ---------------------------------------------------------------
  # Diagnostics

  @doc """
  Record the diagnostics a server published for one document
  version. A publish for a newer version prunes the superseded
  version's entry (versions only move forward per document).
  """
  def put_diagnostics(workspace, server_id, uri, version, diagnostics)
      when is_binary(server_id) and is_binary(uri) and is_integer(version) and
             is_list(diagnostics) do
    case :ets.lookup(@diagnostics, {workspace, server_id, uri, :latest}) do
      [{_key, ^version}] ->
        # A republish for the current version replaces it.
        :ets.insert(@diagnostics, {{workspace, server_id, uri, version}, diagnostics})

      [{_key, previous}] when version > previous ->
        :ets.delete(@diagnostics, {workspace, server_id, uri, previous})
        :ets.insert(@diagnostics, {{workspace, server_id, uri, version}, diagnostics})
        :ets.insert(@diagnostics, {{workspace, server_id, uri, :latest}, version})

      [{_key, _newer}] ->
        # An out-of-order publish for a superseded version: the
        # broker never reads superseded versions, and letting it
        # land would prune the current entry and move the latest
        # pointer backwards. Dropped.
        :ok

      [] ->
        :ets.insert(@diagnostics, {{workspace, server_id, uri, version}, diagnostics})
        :ets.insert(@diagnostics, {{workspace, server_id, uri, :latest}, version})
    end

    :ok
  end

  @doc "The diagnostics published for exactly this version, or :none."
  def diagnostics(workspace, server_id, uri, version) do
    case :ets.lookup(@diagnostics, {workspace, server_id, uri, version}) do
      [{_key, diagnostics}] -> {:ok, diagnostics}
      [] -> :none
    end
  end

  @doc "The newest version diagnostics were published for, or :none."
  def latest_diagnostics_version(workspace, server_id, uri) do
    case :ets.lookup(@diagnostics, {workspace, server_id, uri, :latest}) do
      [{_key, version}] -> {:ok, version}
      [] -> :none
    end
  end

  # ---------------------------------------------------------------
  # Open-document mirror

  @doc "Mirror what the broker told (or is about to tell) a server about a document."
  def put_document(workspace, server_id, uri, %{version: version, text: text} = doc)
      when is_integer(version) and is_binary(text) do
    :ets.insert(
      @documents,
      {{workspace, server_id, uri},
       %{version: version, text: text, mtime: Map.get(doc, :mtime), size: Map.get(doc, :size)}}
    )

    :ok
  end

  @doc "The mirrored document entry, or nil."
  def document(workspace, server_id, uri) do
    case :ets.lookup(@documents, {workspace, server_id, uri}) do
      [{_key, doc}] -> doc
      [] -> nil
    end
  end

  @doc "Every mirrored document for one (workspace, server) pair — the replay set."
  def documents(workspace, server_id) do
    @documents
    |> :ets.match_object({{workspace, server_id, :_}, :_})
    |> Enum.map(fn {{_w, _s, uri}, doc} -> {uri, doc} end)
  end

  @doc "Forget one mirrored document (the file was closed or deleted)."
  def delete_document(workspace, server_id, uri) do
    :ets.delete(@documents, {workspace, server_id, uri})
    :ok
  end

  @doc "Drop every entry for one server (test isolation and lane resets)."
  def clear_server(server_id) do
    :ets.match_delete(@diagnostics, {{:_, server_id, :_, :_}, :_})
    :ets.match_delete(@documents, {{:_, server_id, :_}, :_})
    :ok
  end
end
