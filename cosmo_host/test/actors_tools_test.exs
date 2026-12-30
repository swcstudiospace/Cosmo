defmodule CosmoHost.ActorsToolsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Tools.Builtin
  alias CosmoHost.{Actors, KeptTools}

  @reads ~w(actor_state_get actor_state_list)
  @writes ~w(actor_state_put actor_state_delete)

  setup do
    previous = Application.get_env(:cosmo_host, :actors)
    dir = Path.join(System.tmp_dir!(), "actors-tools-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    start_supervised?()

    on_exit(fn ->
      File.rm_rf!(dir)

      if previous,
        do: Application.put_env(:cosmo_host, :actors, previous),
        else: Application.delete_env(:cosmo_host, :actors)
    end)

    %{dir: dir}
  end

  # The application supervises it; a bare test run may not have it yet.
  defp start_supervised? do
    if is_nil(Process.whereis(Actors)), do: start_supervised!(Actors)
  end

  # A port program that keeps the request and token it was given and replies {"ok":true}.
  defp recording_port(dir) do
    request = Path.join(dir, "request.json")
    token = Path.join(dir, "token")
    path = Path.join(dir, "port")

    File.write!(path, """
    #!/bin/sh
    printf '%s' "$RIVET_TOKEN" > #{token}
    len=$(head -c 4 | od -An -tu1 | awk '{print $1*16777216+$2*65536+$3*256+$4}')
    head -c "$len" > #{request}
    printf '\\000\\000\\000\\013{"ok":true}'
    cat > /dev/null
    """)

    File.chmod!(path, 0o755)

    Application.put_env(:cosmo_host, :actors,
      endpoint: "http://127.0.0.1:1",
      token: "test-token",
      binary: path
    )

    %{
      request: fn -> request |> File.read!() |> Jason.decode!() end,
      token: fn -> File.read!(token) end
    }
  end

  test "the four tools are served, reads as sensitive and writes approval-required" do
    for name <- @reads ++ @writes, do: assert(name in KeptTools.tools())
    for name <- @reads, do: assert(name in KeptTools.sensitive_tools())
    for name <- @writes, do: assert(name in KeptTools.approval_required_tools())

    decisions = Map.new(Builtin.tools(), &{&1.name, &1.decision})
    for name <- @reads ++ @writes, do: assert(decisions[name] == "ask")
  end

  test "nothing is configured: the tools say so" do
    Application.delete_env(:cosmo_host, :actors)
    refute Actors.configured?()

    assert {:error, %{"error" => "actors_not_configured: " <> _}} =
             KeptTools.run("actor_state_get", %{"scope" => "bot", "key" => "k"})
  end

  test "a write without approval does nothing", %{dir: dir} do
    recording_port(dir)

    for name <- @writes do
      assert {:error, %{"error" => "approval_required: " <> _}} =
               KeptTools.run(name, %{"scope" => "bot", "key" => "k", "value" => "v"})
    end

    refute File.exists?(Path.join(dir, "request.json"))
  end

  test "only the declared arguments and the operation reach the port", %{dir: dir} do
    sent = recording_port(dir)

    assert {:ok, %{"ok" => true}} =
             KeptTools.run("actor_state_put", %{
               "scope" => "bot",
               "key" => "k",
               "value" => "v",
               "approved" => true,
               "op" => "delete",
               "extra" => "x"
             })

    assert sent.request.() == %{"op" => "put", "scope" => "bot", "key" => "k", "value" => "v"}
    assert sent.token.() == "test-token"
  end

  test "a receipt names the scope, key and digest, never the value" do
    detail = Actors.detail(%{"op" => "put", "scope" => "bot", "key" => "k", "value" => "secret"})

    assert detail =~ ~r/^scope=bot key=k sha256=[0-9a-f]{64} bytes=6$/
    refute detail =~ "secret"
    assert Actors.detail(%{"op" => "delete", "scope" => "bot", "key" => "k"}) == "scope=bot key=k"
  end
end
