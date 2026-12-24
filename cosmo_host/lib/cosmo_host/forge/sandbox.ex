defmodule CosmoHost.Forge.Sandbox do
  @moduledoc """
  The bubblewrap jail candidate code runs in during forge verification.

  A candidate is caller-supplied Elixir, so it gets no network, no
  host processes, no host environment and no view of the filesystem
  beyond `/usr`, the Erlang and Elixir installs, the read-only paths
  the caller names and its own directory (read-write). `/tmp` and
  `/home` are empty tmpfs mounts.

  Fails closed: without a working `bwrap` nothing runs. There is no
  unsandboxed fallback in any environment.
  """

  alias CosmoHost.Connections.Exec

  # Starting an empty jail takes well under this.
  @probe_timeout_s 10

  @type error :: :unavailable | %{exit: integer(), output: String.t()}

  @doc """
  Run `cmd` with `args` inside the jail, with `dir` as its writable
  working directory, under a `timeout_s` cap. `cmd` is resolved on the
  jail's `PATH`.

  Options:

    * `:ro_binds` - extra files or directories to expose read-only.
    * `:bwrap` - the `bwrap` executable (default: found on the host's `PATH`).

  Returns `{:error, :unavailable}` when `bwrap` is missing or cannot
  set the jail up.
  """
  @spec run(String.t(), [String.t()], Path.t(), pos_integer(), keyword()) ::
          {:ok, String.t()} | {:error, error()}
  def run(cmd, args, dir, timeout_s, opts \\ []) do
    case Keyword.get_lazy(opts, :bwrap, fn -> System.find_executable("bwrap") end) do
      nil ->
        {:error, :unavailable}

      bwrap ->
        dir = Path.expand(dir)
        jail = jail_args(Keyword.get(opts, :ro_binds, []))
        binds = jail ++ ["--bind", dir, dir, "--chdir", dir]
        argv = binds ++ ["--", cmd | args]

        with {:error, failure} <- exec(bwrap, argv, timeout_s) do
          # Tell a jail that cannot start apart from a command that failed in it.
          probe = binds ++ ["--", "/usr/bin/true"]

          case exec(bwrap, probe, min(timeout_s, @probe_timeout_s)) do
            {:ok, _} -> {:error, failure}
            {:error, _} -> {:error, :unavailable}
          end
        end
    end
  end

  # `env -i`: `--clearenv` alone leaves the host environment readable in
  # `/proc/1/environ`, because pid 1 of the jail is bwrap itself.
  defp exec(bwrap, argv, timeout_s) do
    Exec.cmd("/usr/bin/env", ["-i", bwrap | argv], timeout_s)
  end

  # Order matters: the tmpfs mounts come before the binds, so an install
  # or candidate directory under /tmp or /home stays visible.
  defp jail_args(ro_binds) do
    erlang_root = to_string(:code.root_dir())

    # lib_dir is <elixir root>/lib/elixir, possibly spelled with `bin/..`.
    elixir_root =
      :code.lib_dir(:elixir)
      |> to_string()
      |> Path.join("../..")
      |> Path.expand()

    path =
      Enum.join(
        [Path.join(elixir_root, "bin"), Path.join(erlang_root, "bin"), "/usr/bin", "/bin"],
        ":"
      )

    List.flatten([
      ["--unshare-all", "--die-with-parent", "--new-session", "--clearenv"],
      # No namespaces inside the jail: nothing there can rebuild privileges.
      ["--unshare-user", "--disable-userns"],
      ["--ro-bind", "/usr", "/usr"],
      Enum.map(["/bin", "/lib", "/lib64", "/sbin"], &root_dir_args/1),
      Enum.map(
        ["/etc/ld.so.cache", "/etc/ld.so.conf.d", "/etc/alternatives"],
        &["--ro-bind-try", &1, &1]
      ),
      ["--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--tmpfs", "/home"],
      Enum.map([erlang_root, elixir_root | ro_binds], &["--ro-bind", &1, &1]),
      ["--setenv", "PATH", path, "--setenv", "HOME", "/tmp", "--setenv", "LANG", "C.UTF-8"]
    ])
  end

  # Mirror the host: a symlink into /usr on merged-usr systems, else the directory.
  defp root_dir_args(path) do
    case File.read_link(path) do
      {:ok, target} -> ["--symlink", target, path]
      {:error, _} -> if File.dir?(path), do: ["--ro-bind", path, path], else: []
    end
  end
end
