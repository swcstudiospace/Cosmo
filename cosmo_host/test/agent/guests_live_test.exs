# Origin: wanda
defmodule CosmoHost.Agent.GuestsLiveTest do
  @moduledoc """
  Guests on a Nomad that runs, as `deploy/guests/install.sh` leaves a server. Excluded by default;
  run it there by name, as the account that runs the host:

      mix test --only guests_live test/agent/guests_live_test.exs

  It reads Nomad's address, token and certificates from `COSMO_GUESTS_ENV`
  (`/etc/cosmo-guest/guests.env`), runs the `nomad` at `COSMO_NOMAD_CLI`, and tries each kernel of
  `COSMO_GUEST_KERNELS` (`linux asterinas`).
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias CosmoHost.Agent.Guests
  alias CosmoHost.Agent.Jobs
  alias CosmoHost.Agent.Shown
  alias CosmoHost.Agent.Tools

  @moduletag :guests_live
  @moduletag timeout: 600_000

  setup do
    env_file = System.get_env("COSMO_GUESTS_ENV", "/etc/cosmo-guest/guests.env")

    [token] =
      Regex.run(~r/^COSMO_NOMAD_TOKEN=(.+)$/m, File.read!(env_file), capture: :all_but_first)

    %{env_file: env_file, token: token}
  end

  defp configure(env_file, kernel) do
    cli = System.get_env("COSMO_NOMAD_CLI", "/usr/local/bin/nomad")
    Application.put_env(:cosmo_host, :agent_guests, env_file: env_file, kernel: kernel, cli: cli)
    on_exit(fn -> Application.delete_env(:cosmo_host, :agent_guests) end)
  end

  defp run(session, command) do
    assert {:ok, result} = Jobs.run(session, Guests.work(), command, 60_000)
    result.stdout.data
  end

  # The reads of the test stand in for the journal a session would keep.
  defp tool(session, name, args) do
    reads = Process.get({:reads, session}, [])
    shown = Shown.versions([%{"kind" => "assistant"} | reads])
    context = %{session_id: session, shown: shown}
    result = Tools.lookup(Tools.Workspace.tools(), name).run.(args, context)

    with "workspace_read" <- name, {:ok, text} <- result do
      row = %{
        "kind" => "tool_result",
        "name" => name,
        "status" => "ok",
        "seq" => 0,
        "content" => text
      }

      Process.put({:reads, session}, [row | reads])
    end

    result
  end

  defp sha(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

  # The executor's write, rename, list and walk on this guest's kernel.
  defp file_tools(session) do
    path = "lib/deep/new.txt"
    first = "one\nneedle\n"
    args = %{"path" => path, "hash" => "absent", "content" => first}
    assert {:ok, _} = tool(session, "workspace_write", args)
    assert {:error, _exists} = tool(session, "workspace_write", args)
    assert run(session, "cat #{path}") == first

    assert {:ok, _} = tool(session, "workspace_read", %{"path" => path})
    edit = %{"path" => path, "hash" => sha(first), "edits" => [[1, 1, "ONE"]]}
    assert {:ok, _} = tool(session, "workspace_edit", edit)
    second = "ONE\nneedle\n"
    assert run(session, "cat #{path}") == second

    assert {:ok, _} = tool(session, "workspace_read", %{"path" => path})
    over = %{"path" => path, "hash" => sha(second), "content" => "needle again\n"}
    assert {:ok, _} = tool(session, "workspace_write", over)

    assert {:ok, "lib/deep/new.txt:1: needle again"} =
             tool(session, "workspace_search", %{"pattern" => "needle"})

    assert {:ok, "deep/"} = tool(session, "workspace_list", %{"path" => "lib"})

    # A relative link that stays inside the tree is followed, up and down again.
    run(session, "ln -s ../lib/deep/new.txt lib/link")
    assert {:ok, linked} = tool(session, "workspace_read", %{"path" => "lib/link"})
    assert linked =~ "1|needle again"

    # Nothing of a staged file is left behind.
    assert run(session, "ls -A lib/deep") == "new.txt\n"
  end

  for kernel <- String.split(System.get_env("COSMO_GUEST_KERNELS", "linux asterinas")) do
    test "two sessions on the #{kernel} kernel", %{env_file: env_file, token: token} do
      configure(env_file, unquote(kernel))
      start_supervised!(Guests)
      one = "live-#{unquote(kernel)}-#{System.system_time()}-1"
      two = "live-#{unquote(kernel)}-#{System.system_time()}-2"

      on_exit(fn ->
        # This test's own pool has stopped by now.
        configure_again = [env_file: env_file, kernel: unquote(kernel)]
        Application.put_env(:cosmo_host, :agent_guests, configure_again)
        {:ok, pool} = Guests.start_link([])
        for session <- [one, two], do: :ok = Guests.discard(session)
        Supervisor.stop(pool)
        Application.delete_env(:cosmo_host, :agent_guests)
      end)

      log =
        capture_log(fn ->
          IO.puts(run(one, "uname -srm"))

          # A work tree, and processes, of its own.
          run(one, "echo one > mine")
          assert {:ok, _job} = Jobs.start(one, Guests.work(), "sleep 600", 700_000)
          assert run(two, "ls -A") == ""
          refute run(two, "ps -o args") =~ "sleep 600"

          # No network but the loopback; the root is read-only; /tmp is writable.
          assert run(one, "/sbin/ip -o link | cut -d: -f2 | tr -d ' '") == "lo\n"

          assert run(one, "touch /usr/local/bin/probe 2>/dev/null || echo refused") ==
                   "refused\n"

          assert run(one, "echo t > /tmp/t && cat /tmp/t") == "t\n"
          refute run(one, "env; cat /proc/1/environ | tr '\\0' '\\n'") =~ token

          # Every capability is dropped, and the empty bounding set means none can be gained.
          status = run(one, "grep -E '^Cap(Eff|Prm|Bnd):' /proc/self/status")
          IO.puts(status)

          for set <- ["CapEff", "CapPrm", "CapBnd"] do
            assert status =~ Regex.compile!("^#{set}:\\s+0+$", "m")
          end

          # The file tools act on the same tree.
          assert {:ok, text} = tool(one, "workspace_read", %{"path" => "mine"})
          assert text =~ "1|one"
          file_tools(one)

          # A lost attachment: the files stay, what it ran does not.
          {:ok, guest} = Guests.ensure(one)
          monitor = Process.monitor(guest)
          Process.exit(guest, :kill)
          assert_receive {:DOWN, ^monitor, :process, ^guest, _reason}
          assert run(one, "cat mine") == "one\n"
          refute run(one, "ps -o args") =~ "sleep 600"

          # Discarded, a session's next guest is new.
          assert Guests.discard(one) == :ok
          assert run(one, "ls -A") == ""
        end)

      refute log =~ token
    end
  end
end
