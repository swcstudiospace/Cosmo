defmodule CosmoHost.AgentOsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.AgentOs

  setup do
    previous = Application.get_env(:cosmo_host, :agentos)
    dir = Path.join(System.tmp_dir!(), "agentos-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    on_exit(fn ->
      File.rm_rf!(dir)

      if previous,
        do: Application.put_env(:cosmo_host, :agentos, previous),
        else: Application.delete_env(:cosmo_host, :agentos)
    end)

    %{dir: dir}
  end

  # A port program that sends each frame back, whatever its arguments.
  defp echo(dir, body \\ "exec cat") do
    path = Path.join(dir, "port")
    File.write!(path, "#!/bin/sh\n#{body}\n")
    File.chmod!(path, 0o755)
    Application.put_env(:cosmo_host, :agentos, shared: dir, sidecar: "/unused", binary: path)
  end

  test "is off until a shared folder and a sidecar are configured" do
    Application.delete_env(:cosmo_host, :agentos)
    refute AgentOs.configured?()
    assert {:error, "agentos_not_configured" <> _} = AgentOs.request(%{"op" => "list"})
  end

  test "a reply carries the result or the reason", %{dir: dir} do
    echo(dir)

    assert {:ok, %{"op" => "stat", "size" => 3}} =
             AgentOs.request(%{"op" => "stat", "ok" => true, "size" => 3})

    assert {:error, "no such file"} =
             AgentOs.request(%{"op" => "stat", "ok" => false, "error" => "no such file"})
  end

  test "a malformed reply fails closed and the next request starts clean", %{dir: dir} do
    echo(dir)
    assert {:error, "agentos_unavailable" <> _} = AgentOs.request(%{"op" => "stat"})
    assert {:ok, _} = AgentOs.request(%{"op" => "stat", "ok" => true})
  end

  test "a port that ends or cannot start is an error", %{dir: dir} do
    echo(dir, "exit 3")
    assert {:error, "agentos_unavailable" <> _} = AgentOs.request(%{"op" => "list"})

    Application.put_env(:cosmo_host, :agentos,
      shared: dir,
      sidecar: "/unused",
      binary: Path.join(dir, "missing")
    )

    assert {:error, "agentos_unavailable" <> _} = AgentOs.request(%{"op" => "list"})
  end

  test "a request the host cannot encode is refused", %{dir: dir} do
    echo(dir)
    assert {:error, "request is not valid JSON text"} = AgentOs.request(%{"op" => <<0xFF>>})
  end
end
