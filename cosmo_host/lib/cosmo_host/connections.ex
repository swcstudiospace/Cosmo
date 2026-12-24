defmodule CosmoHost.Connections do
  @moduledoc """
  The five connections (Wave 4): Core, Ultrathink, Substrate, Swarm
  and Realm as OTP-supervised clients inside the host.

  Each connection is one `CosmoHost.Connections.Client` process under
  `CosmoHost.Connections.Supervisor`, holding a transport module that
  reaches the system's **existing surface at its current admitted
  scope** (ADR-001 §4) the same way the estate's connector for that
  system reaches it — Core's registry script, Ultrathink's loopback
  MCP over mTLS, Substrate's loopback MCP, Swarm's live script,
  Realm's CLI. No new credentials, no widened scope, no new listener
  on any estate service, and no fallback across surfaces: a failed
  read is reported as that connection's failure, never rerouted.
  """

  alias CosmoHost.Connections.Client

  @clients [
    core: CosmoHost.Connections.Core,
    ultrathink: CosmoHost.Connections.Ultrathink,
    substrate: CosmoHost.Connections.Substrate,
    swarm: CosmoHost.Connections.Swarm,
    realm: CosmoHost.Connections.Realm
  ]

  @doc "The connection set: `[{name_atom, transport_module}]`, in ADR order."
  def clients, do: @clients

  @doc "Connection names as strings, in ADR order."
  def names, do: Enum.map(@clients, fn {name, _mod} -> Atom.to_string(name) end)

  @doc "Whether the connection clients are started (config; off in test)."
  def enabled?, do: Keyword.get(cfg(), :enabled, true)

  @doc "One config value for the connections (paths and endpoints only — never secrets)."
  def cfg(key, default \\ nil), do: Keyword.get(cfg(), key, default)

  @doc "An estate repo path from config, expanded (`~/src/repos/…` by default)."
  def repo(key) do
    cfg(key) |> Path.expand()
  end

  defp cfg, do: Application.get_env(:cosmo_host, __MODULE__, [])

  @doc """
  Resolve a caller-supplied name to the admitted connection's atom —
  only names in the fixed set resolve (no atom is ever minted from
  input).
  """
  def resolve(name) when is_binary(name) do
    Enum.find_value(@clients, :error, fn {atom, _mod} ->
      if Atom.to_string(atom) == name, do: {:ok, atom}
    end)
  end

  def resolve(_), do: :error

  @doc """
  Run one connection's live read through its supervised client.
  Returns the transport's `{:ok, summary} | {:error, reason}`.
  """
  def probe(name) when is_atom(name), do: Client.probe(name)

  @doc "The client's last probe entry (`%{result, at}`) or `nil`."
  def last(name) when is_atom(name), do: Client.last(name)

  @doc "Per-connection status: client pid + last probe entry."
  def status do
    Enum.map(@clients, fn {name, _mod} ->
      %{
        "name" => Atom.to_string(name),
        "pid" => pid_string(Client.whereis(name)),
        "last" => format_last(Client.last(name))
      }
    end)
  end

  @doc """
  Kill one connection's client process and wait for its supervisor to
  raise it under a new pid — the supervision proof. Returns
  `{:ok, %{old_pid, new_pid}}` (pid strings) or `{:error, reason}`.
  """
  def kill(name) when is_atom(name) do
    case Client.whereis(name) do
      nil ->
        {:error, "no client process for #{name}"}

      pid ->
        Process.exit(pid, :kill)
        await_new_pid(name, pid, 50)
    end
  end

  defp await_new_pid(_name, _old_pid, 0), do: {:error, "client did not restart in time"}

  defp await_new_pid(name, old_pid, tries) do
    case Client.whereis(name) do
      pid when is_pid(pid) and pid != old_pid ->
        {:ok, %{"old_pid" => pid_string(old_pid), "new_pid" => pid_string(pid)}}

      _ ->
        Process.sleep(100)
        await_new_pid(name, old_pid, tries - 1)
    end
  end

  defp pid_string(pid) when is_pid(pid), do: inspect(pid)
  defp pid_string(_), do: nil

  defp format_last(nil), do: nil

  defp format_last(%{result: result, at: at}) do
    %{"at" => at, "result" => format_result(result)}
  end

  @doc "Format a probe result for the JSON surface."
  def format_result({:ok, summary}), do: %{"ok" => true, "summary" => summary}
  def format_result({:error, reason}), do: %{"ok" => false, "error" => to_string(reason)}
end
