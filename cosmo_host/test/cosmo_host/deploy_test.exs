defmodule CosmoHost.DeployTest do
  # The runtime.exs test sets process-global environment variables.
  use ExUnit.Case, async: false

  @deploy Path.expand("../../deploy", __DIR__)
  @watchdog Path.join(@deploy, "cosmo-host-health.sh")

  setup do
    state = Path.join(System.tmp_dir!(), "cosmo-watchdog-#{System.unique_integer([:positive])}")
    File.mkdir_p!(state)
    on_exit(fn -> File.rm_rf!(state) end)

    # A stub that logs its arguments. `systemctl is-failed` succeeds once the
    # test has made a `failed` file.
    stub(state, "systemctl", ~S"""
    echo "$*" >>"$STUB_DIR/systemctl.log"
    [[ $1 != is-failed ]] || [[ -e $STUB_DIR/failed ]]
    """)

    # The ready URL is derived from a health URL that ends in /health.
    ready!(state, ~s({"ready":true,"checks":{"agent_supervisor":"ok","turn_core":"ok"}}))

    %{state: state, health: Path.join(state, "health")}
  end

  defp ready!(state, body), do: File.write!(Path.join(state, "ready"), body)

  defp stub(state, name, script) do
    bin = Path.join(state, "bin")
    File.mkdir_p!(bin)
    path = Path.join(bin, name)
    File.write!(path, "#!/usr/bin/env bash\n" <> script)
    File.chmod!(path, 0o755)
  end

  defp stub_env(state),
    do: [{"STUB_DIR", state}, {"PATH", Path.join(state, "bin") <> ":" <> System.get_env("PATH")}]

  defp calls(state, name) do
    case File.read(Path.join(state, name <> ".log")) do
      {:ok, log} -> String.split(log, "\n", trim: true)
      {:error, :enoent} -> []
    end
  end

  defp probe(state, url) do
    {out, 0} = watchdog(state, url, [{"RESTART_CMD", "echo restarted"}])
    out =~ "restarted"
  end

  defp watchdog(state, url, extra) do
    env = [{"STATE_DIRECTORY", state}, {"HEALTH_URL", url}, {"HEALTH_FAILS", "2"}]
    System.cmd("bash", [@watchdog], env: env ++ stub_env(state) ++ extra)
  end

  test "restarts only after the limit of failed probes in a row", %{state: state, health: health} do
    missing = "file://" <> health
    refute probe(state, missing)
    assert probe(state, missing)
    # The count starts over after a restart.
    refute probe(state, missing)
  end

  test "a healthy probe resets the count; a host without its native core is unhealthy", %{
    state: state,
    health: health
  } do
    url = "file://" <> health

    refute probe(state, url)
    File.write!(health, ~s({"status":"ok","native":"loaded"}))
    refute probe(state, url)
    File.write!(health, ~s({"status":"ok","native":"not_loaded"}))
    refute probe(state, url)
    assert probe(state, url)
  end

  test "the watchdog restarts for a dead agent engine, not for what a restart cannot mend", %{
    state: state,
    health: health
  } do
    url = "file://" <> health
    File.write!(health, ~s({"status":"ok","native":"loaded"}))

    ready!(state, ~s({"checks":{"agent_supervisor":"ok","journal":"down","ledger":"down"}}))
    refute probe(state, url)
    refute probe(state, url)

    ready!(state, ~s({"checks":{"agent_supervisor":"ok","turn_core":"down"}}))
    refute probe(state, url)
    assert probe(state, url)

    ready!(state, ~s({"checks":{"agent_supervisor":"down"}}))
    refute probe(state, url)
    assert probe(state, url)
  end

  test "a unit systemd has given up on is reset and started; an operator's stop is kept", %{
    state: state,
    health: health
  } do
    missing = "file://" <> health
    default = [{"RESTART_CMD", nil}]

    # Stopped on purpose: not failed, so only try-restart, which leaves it stopped.
    for _ <- 1..2, do: watchdog(state, missing, default)

    assert calls(state, "systemctl") == [
             "is-failed --quiet cosmo-host.service",
             "try-restart cosmo-host.service"
           ]

    File.rm!(Path.join(state, "systemctl.log"))
    File.write!(Path.join(state, "failed"), "")
    for _ <- 1..2, do: watchdog(state, missing, default)

    assert calls(state, "systemctl") == [
             "is-failed --quiet cosmo-host.service",
             "reset-failed cosmo-host.service",
             "start cosmo-host.service"
           ]
  end

  test "the alert posts once, and nothing without a webhook", %{state: state} do
    script = Path.join(@deploy, "cosmo-host-alert.sh")

    stub(state, "curl", ~S"""
    printf '%s\n' "$*" >>"$STUB_DIR/curl.log"
    """)

    alert = fn url ->
      env = [{"COSMO_ALERT_WEBHOOK_URL", url} | stub_env(state)]
      {_, 0} = System.cmd("bash", [script, "cosmo-host.service"], env: env)
    end

    alert.(nil)
    assert calls(state, "curl") == []

    alert.("http://alerts.invalid/hook")
    assert [posted] = calls(state, "curl")
    assert posted =~ ~s("unit":"cosmo-host.service")
    assert posted =~ "http://alerts.invalid/hook"
  end

  test "a release is healthy only with its agent engine up", %{state: state, health: health} do
    # The script's own gate, run without the build around it.
    script = ~S"""
    sleep() { :; }
    eval "$(sed -n '/^healthy() {/,/^}/p' "$1")"
    health=$2
    healthy
    """

    release = Path.join(@deploy, "release.sh")

    healthy = fn ->
      args = ["-c", script, "bash", release, "file://" <> health]
      {_, status} = System.cmd("bash", args, stderr_to_stdout: true)
      status == 0
    end

    File.write!(health, ~s({"status":"ok","native":"loaded"}))

    for down <- ["agent_supervisor", "agent_between_turns", "journal", "turn_core"] do
      checks = %{"agent_supervisor" => "ok"} |> Map.put(down, "down")
      ready!(state, Jason.encode!(%{ready: false, checks: checks}))
      refute healthy.()
    end

    # Another dependency being down does not roll a release back.
    ready!(state, ~s({"ready":false,"checks":{"agent_supervisor":"ok","ledger":"down"}}))
    assert healthy.()
  end

  test "the units alert only on giving up, and the host runs and is built as prod" do
    for unit <- ["cosmo-host", "cosmo-actors", "cosmo-rivet-engine"] do
      lines = @deploy |> Path.join(unit <> ".service") |> File.read!() |> String.split("\n")
      assert "RestartMode=direct" in lines
      assert "OnFailure=cosmo-host-alert@%n.service" in lines
      assert "StartLimitBurst=20" in lines
    end

    assert File.read!(Path.join(@deploy, "cosmo-host.service")) =~ "\nEnvironment=MIX_ENV=prod\n"
    assert File.read!(Path.join(@deploy, "release.sh")) =~ "export MIX_ENV=prod\n\tmix deps.get"
  end

  test "a prod boot needs the secret and takes LiveView sockets from loopback" do
    names = ["SECRET_KEY_BASE", "PHX_HOST", "PHX_CHECK_ORIGIN", "PHX_BIND"]
    previous = Map.new(names, &{&1, System.get_env(&1)})

    on_exit(fn ->
      Enum.each(previous, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)
    end)

    Enum.each(names, &System.delete_env/1)
    runtime = Path.expand("../../config/runtime.exs", __DIR__)
    read = fn -> Config.Reader.read!(runtime, env: :prod, target: :host) end

    assert_raise RuntimeError, ~r/SECRET_KEY_BASE/, read

    System.put_env("SECRET_KEY_BASE", String.duplicate("k", 64))
    origins = fn -> read.()[:cosmo_host][CosmoHostWeb.Endpoint][:check_origin] end
    assert origins.() == ["//localhost", "//127.0.0.1"]

    System.put_env("PHX_HOST", "cosmo.example.net")
    assert "//cosmo.example.net" in origins.()

    System.put_env("PHX_CHECK_ORIGIN", "//only.example.net")
    assert origins.() == ["//only.example.net"]
  end
end
