# Origin: wanda
defmodule CosmoHost.Agent.Guests do
  @moduledoc """
  A guest for each session: its shell, job and file tools run in a Kata microVM of its own, with no
  network and a read-only root, instead of in the host's jail. Opt-in: nothing here runs unless
  `config :cosmo_host, :agent_guests` is set, and once it is set there is no fallback to the host.

      config :cosmo_host, :agent_guests, env_file: "/etc/cosmo-guest/guests.env"

  `env_file` is what `deploy/guests/install.sh` writes: Nomad's address, the host's token and the
  certificates. In its place `nomad:` gives the options of `CosmoHost.Agent.Guests.Nomad.new/1`.
  Optional: `kernel` (`"linux"`, or `"asterinas"`), `cli` (the `nomad` program,
  `/usr/local/bin/nomad`), `wait`, the milliseconds a guest may take to start (60,000), and
  `idle_timeout`, the milliseconds without tool use after which a guest is discarded (1,800,000,
  30 minutes; `:infinity` never). A running job counts as use. The session's next tool use makes a
  new guest, with an empty work tree.

  Nomad runs one `cosmo-guest` job for each session, and the host attaches `cosmo-executor` to it
  with `nomad alloc exec`. A guest is made when its session first needs a tool, is found again
  after the host has restarted, and is discarded when a child or review session's turn ends
  or once idle (`discard/1` at once). The work tree is the guest's `/alloc/data`, empty when it is made.
  """

  use Supervisor

  alias CosmoHost.Agent.Guests.{Keeper, Nomad, Reaper}

  require Logger

  @work "/alloc/data"
  @registry Module.concat(__MODULE__, "Registry")
  @keepers Module.concat(__MODULE__, "Keepers")

  @doc "Whether sessions are configured to run in guests."
  @spec enabled?() :: boolean()
  def enabled?, do: Application.get_env(:cosmo_host, :agent_guests) != nil

  @doc "The work tree inside a guest."
  @spec work() :: String.t()
  def work, do: @work

  @doc "Starts the pool from the application's configuration; `:ignore` when guests are off."
  @spec start_link(term()) :: Supervisor.on_start()
  def start_link(_arg) do
    case Application.get_env(:cosmo_host, :agent_guests) do
      nil ->
        :ignore

      opts ->
        case configure(opts) do
          {:ok, config} ->
            Supervisor.start_link(__MODULE__, config, name: __MODULE__)

          {:error, message} ->
            # The tools then say that no guest is available; they never run on the host instead.
            Logger.error("agent guests are configured but cannot start: #{message}")
            :ignore
        end
    end
  end

  @doc "The session's guest client, made or found first if there is none."
  @spec ensure(String.t()) :: {:ok, pid()} | {:error, String.t()}
  def ensure(session_id), do: ask(key(session_id), :guest, 3)

  @doc """
  Ends the session's guest and empties its work tree. A session without a guest is left alone, and
  so is one whose guest has ended already: Nomad removes that tree when it collects the job.
  """
  @spec discard(String.t()) :: :ok | {:error, String.t()}
  def discard(session_id) do
    if enabled?(), do: ask(key(session_id), :discard, 3), else: :ok
  end

  @doc false
  # For the reaper: a guest found in Nomad gets a keeper, so that its idle time runs even when
  # nothing has used it since this pool started. `jobs` is what the reaper's one listing said.
  def keep(key, jobs \\ nil) do
    with {:ok, config} <- config() do
      name = {:via, Registry, {@registry, key}}
      keeper({Keeper, {name, config, key, jobs}})
    end
  end

  @doc "What stands for a session in Nomad, whatever its id looks like."
  @spec key(String.t()) :: String.t()
  def key(session_id),
    do: "s" <> binary_part(Base.encode16(:crypto.hash(:sha256, session_id), case: :lower), 0, 32)

  @impl true
  def init(config) do
    children = [
      {Registry, keys: :unique, name: @registry, meta: [config: config]},
      {DynamicSupervisor, name: @keepers},
      {Reaper, config}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  defp configure(opts) do
    with {:ok, nomad} <- nomad_options(opts) do
      {:ok,
       %{
         nomad: Nomad.new(nomad),
         kernel: Keyword.get(opts, :kernel, "linux"),
         cli: Keyword.get(opts, :cli, "/usr/local/bin/nomad"),
         work: @work,
         wait: Keyword.get(opts, :wait, 60_000),
         idle_timeout: Keyword.get(opts, :idle_timeout, 1_800_000)
       }}
    end
  rescue
    error in [ArgumentError, KeyError] -> {:error, Exception.message(error)}
  end

  defp nomad_options(opts) do
    case Keyword.fetch(opts, :env_file) do
      {:ok, path} -> read_env_file(path)
      :error -> {:ok, Keyword.fetch!(opts, :nomad)}
    end
  end

  # The names that install.sh writes.
  @settings [
    address: "COSMO_NOMAD_ADDR",
    token: "COSMO_NOMAD_TOKEN",
    cacert: "COSMO_NOMAD_CACERT",
    cert: "COSMO_NOMAD_CLIENT_CERT",
    key: "COSMO_NOMAD_CLIENT_KEY"
  ]

  defp read_env_file(path) do
    case File.read(path) do
      {:ok, text} ->
        values =
          for line <- String.split(text, "\n", trim: true),
              [name, value] <- [String.split(line, "=", parts: 2)],
              into: %{},
              do: {name, value}

        case Enum.reject(@settings, fn {_key, name} -> Map.has_key?(values, name) end) do
          [] -> {:ok, Enum.map(@settings, fn {key, name} -> {key, values[name]} end)}
          [{_key, name} | _] -> {:error, "#{path} does not set #{name}"}
        end

      {:error, reason} ->
        {:error, "#{path} cannot be read: #{:file.format_error(reason)}"}
    end
  end

  # A keeper that is on its way out says nothing or `:gone`, and another is started.
  defp ask(_key, _what, 0), do: unavailable()

  defp ask(key, what, tries) do
    name = {:via, Registry, {@registry, key}}

    # A discard at its longest finds where the guest runs, empties it, ends it and waits for Nomad
    # to see that: two waits and two commands of a minute each.
    with {:ok, config} <- config(),
         {:ok, keeper} <- keeper({Keeper, {name, config, key}}),
         answer when answer != :gone <- GenServer.call(keeper, what, 2 * config.wait + 150_000) do
      answer
    else
      # The pool is not running, or the keeper or its supervisor is on its way out.
      _gone -> ask(key, what, tries - 1)
    end
  catch
    :exit, {reason, _call} when reason in [:noproc, :normal] -> ask(key, what, tries - 1)
    :exit, _reason -> unavailable()
  end

  # A registry that is not there, as while the pool starts again, raises instead of answering.
  defp config do
    Registry.meta(@registry, :config)
  rescue
    ArgumentError -> :error
  end

  defp keeper(child) do
    case DynamicSupervisor.start_child(@keepers, child) do
      {:error, {:already_started, pid}} -> {:ok, pid}
      started -> started
    end
  end

  defp unavailable, do: {:error, "the guest is not available"}
end
