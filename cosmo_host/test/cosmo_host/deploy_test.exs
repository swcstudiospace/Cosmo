defmodule CosmoHost.DeployTest do
  use ExUnit.Case, async: true

  @watchdog Path.expand("../../deploy/cosmo-host-health.sh", __DIR__)

  setup do
    state = Path.join(System.tmp_dir!(), "cosmo-watchdog-#{System.unique_integer([:positive])}")
    File.mkdir_p!(state)
    on_exit(fn -> File.rm_rf!(state) end)
    %{state: state, health: Path.join(state, "health.json")}
  end

  defp probe(state, url) do
    env = [
      {"STATE_DIRECTORY", state},
      {"HEALTH_URL", url},
      {"HEALTH_FAILS", "2"},
      {"RESTART_CMD", "echo restarted"}
    ]

    {out, 0} = System.cmd("bash", [@watchdog], env: env)
    out =~ "restarted"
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
end
