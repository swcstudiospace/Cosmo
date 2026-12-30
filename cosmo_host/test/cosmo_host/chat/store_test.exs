defmodule CosmoHost.Chat.StoreTest do
  # async: false — the store's directory comes from Application env.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias CosmoHost.Chat

  @first "agt-00000000000000a1"
  @second "agt-00000000000000b2"

  setup do
    base = Path.join(System.tmp_dir!(), "cosmo-chat-store-#{System.unique_integer([:positive])}")
    dir = Path.join(base, "chats")
    previous = Application.fetch_env(:cosmo_host, :chat_dir)
    Application.put_env(:cosmo_host, :chat_dir, dir)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:cosmo_host, :chat_dir, value)
        :error -> Application.delete_env(:cosmo_host, :chat_dir)
      end

      File.rm_rf!(base)
    end)

    %{base: base, dir: dir}
  end

  test "create, get and list, most recently updated first", %{dir: dir} do
    assert Chat.list() == []
    assert {:error, :not_found} = Chat.get(@first)

    assert {:ok, first} = Chat.create(@first, title: "  First chat  ")
    assert %{title: "First chat", pinned: false, archived: false, plugins: %{}} = first
    assert {:ok, ^first} = Chat.get(@first)
    assert {:error, :exists} = Chat.create(@first)

    assert {:ok, second} = Chat.create(@second)
    assert second.title == nil
    assert Enum.map(Chat.list(), & &1.id) == [@second, @first]

    assert {:ok, _} = Chat.update(@first, pinned: true)
    assert Enum.map(Chat.list(), & &1.id) == [@first, @second]

    assert Bitwise.band(File.stat!(dir).mode, 0o777) == 0o700
    assert Bitwise.band(File.stat!(Path.join(dir, @first <> ".json")).mode, 0o777) == 0o600
  end

  test "title validation" do
    for bad <- ["", "   ", "a\nb", "a\0b", <<255>>, String.duplicate("é", 201), 42] do
      assert {:error, :invalid_title} = Chat.create(@first, title: bad)
    end

    assert {:error, :not_found} = Chat.get(@first)
    assert {:ok, _} = Chat.create(@first, title: String.duplicate("é", 200))
    assert {:error, :invalid_title} = Chat.update(@first, title: " ")
  end

  test "update changes title, pinned and archived and rejects anything else" do
    assert {:error, :not_found} = Chat.update(@first, pinned: true)
    assert {:ok, created} = Chat.create(@first, title: "Before")

    assert {:ok, updated} = Chat.update(@first, title: "After", pinned: true, archived: true)
    assert %{title: "After", pinned: true, archived: true} = updated
    assert updated.created_at == created.created_at
    assert {:ok, ^updated} = Chat.get(@first)

    assert {:ok, %{title: nil, pinned: true}} = Chat.update(@first, %{title: nil})
    assert {:error, :invalid_attrs} = Chat.update(@first, pinned: "yes")
    assert {:error, :invalid_attrs} = Chat.update(@first, id: @second)
  end

  test "project and workspace defaults and persistence", %{dir: dir} do
    assert {:ok, created} = Chat.create(@first)
    assert created.project == nil
    assert created.workspace == nil
    assert {:ok, ^created} = Chat.get(@first)

    assert {:ok, updated} =
             Chat.update(@first, project: "  Cosmo  ", workspace: "/home/user/work dir")

    assert updated.project == "Cosmo"
    assert updated.workspace == "/home/user/work dir"
    assert {:ok, ^updated} = Chat.get(@first)

    assert {:ok, %{project: nil, workspace: nil}} =
             Chat.update(@first, project: nil, workspace: nil)

    assert {:ok, %{project: "Created", workspace: "ws"}} =
             Chat.create(@second, project: "  Created ", workspace: "ws")

    assert %{project: "Created", workspace: "ws"} = Chat.get(@second) |> elem(1)
    assert File.exists?(Path.join(dir, @second <> ".json"))
  end

  test "project and workspace validation" do
    for bad <- ["", "   ", "a\nb", "a\0b", <<255>>, String.duplicate("é", 121), 42, true] do
      assert {:error, :invalid_project} = Chat.create(@first, project: bad)
    end

    for bad <- [
          "",
          <<0>>,
          "a\0b",
          "a\nb",
          "a\rb",
          String.duplicate("x", 501),
          <<255>>,
          42,
          true
        ] do
      assert {:error, :invalid_workspace} = Chat.create(@first, workspace: bad)
    end

    assert {:error, :not_found} = Chat.get(@first)

    assert {:ok, _} =
             Chat.create(@first,
               project: String.duplicate("é", 120),
               workspace: String.duplicate("x", 500)
             )

    assert {:error, :invalid_project} = Chat.update(@first, project: " ")
    assert {:error, :invalid_workspace} = Chat.update(@first, workspace: "a\nb")
  end

  test "older chat files without project and workspace default to nil", %{dir: dir} do
    File.mkdir_p!(dir)

    now =
      DateTime.utc_now()
      |> DateTime.truncate(:second)
      |> DateTime.to_iso8601()

    body = %{
      "id" => @first,
      "title" => "Old chat",
      "pinned" => false,
      "archived" => false,
      "plugins" => %{},
      "created_at" => now,
      "updated_at" => now
    }

    File.write!(Path.join(dir, @first <> ".json"), Jason.encode!(body))

    assert {:ok, chat} = Chat.get(@first)
    assert chat.title == "Old chat"
    assert chat.project == nil
    assert chat.workspace == nil
  end

  test "set_plugin overrides and inherits" do
    assert {:error, :not_found} = Chat.set_plugin(@first, "dir:x", true)
    assert {:ok, _} = Chat.create(@first)

    assert {:ok, %{plugins: %{"dir:x" => true}}} = Chat.set_plugin(@first, "dir:x", true)
    assert {:ok, _} = Chat.set_plugin(@first, "builtin:core", false)
    assert {:ok, %{plugins: plugins}} = Chat.get(@first)
    assert plugins == %{"dir:x" => true, "builtin:core" => false}

    assert {:ok, %{plugins: plugins}} = Chat.set_plugin(@first, "dir:x", nil)
    assert plugins == %{"builtin:core" => false}

    assert {:error, :invalid_plugin_id} = Chat.set_plugin(@first, "", true)
    assert {:error, :invalid_plugin_id} = Chat.set_plugin(@first, "a\nb", true)
  end

  test "plugin defaults persist and a corrupt settings file is not overwritten", %{dir: dir} do
    assert Chat.plugin_defaults() == %{}
    assert :ok = Chat.set_plugin_default("dir:x", false)
    assert :ok = Chat.set_plugin_default("builtin:core", true)
    assert Chat.plugin_defaults() == %{"dir:x" => false, "builtin:core" => true}
    assert Chat.list() == []

    settings = Path.join(dir, "settings.json")
    File.write!(settings, "{nope")

    assert capture_log(fn -> assert Chat.plugin_defaults() == %{} end) =~ "plugin settings"
    assert {:error, :corrupt} = Chat.set_plugin_default("dir:y", true)
    assert File.read!(settings) == "{nope"
  end

  test "delete" do
    assert {:error, :not_found} = Chat.delete(@first)
    assert {:ok, _} = Chat.create(@first)
    assert :ok = Chat.delete(@first)
    assert {:error, :not_found} = Chat.get(@first)
    assert Chat.list() == []
  end

  test "hidden sessions persist idempotently and stay out of the chat list", %{dir: dir} do
    assert Chat.hidden() == MapSet.new()
    assert :ok = Chat.hide(@first)
    assert :ok = Chat.hide(@first)
    assert Chat.hidden() == MapSet.new([@first])
    assert File.exists?(Path.join(dir, "hidden.json"))
    assert Chat.list() == []
    assert {:error, :invalid_id} = Chat.hide("not-a-session")
    assert {:error, :invalid_id} = Chat.hide(nil)
  end

  test "hide announces a change and a corrupt hidden file hides nothing", %{dir: dir} do
    assert :ok = Chat.subscribe()
    assert :ok = Chat.hide(@first)
    assert_receive {:chats_changed}

    path = Path.join(dir, "hidden.json")
    File.write!(path, "{nope")
    assert Chat.hidden() == MapSet.new()

    File.write!(path, Jason.encode!(%{"hidden" => ["not-a-session"]}))
    assert Chat.hidden() == MapSet.new()
  end

  test "subscribers hear about successful writes only" do
    assert :ok = Chat.subscribe()

    assert {:ok, _} = Chat.create(@first)
    assert_receive {:chats_changed}
    assert {:ok, _} = Chat.update(@first, archived: true)
    assert_receive {:chats_changed}
    assert :ok = Chat.set_plugin_default("dir:x", true)
    assert_receive {:chats_changed}
    assert :ok = Chat.delete(@first)
    assert_receive {:chats_changed}

    assert {:error, :not_found} = Chat.delete(@first)
    assert {:error, :invalid_title} = Chat.create(@first, title: "")
    refute_receive {:chats_changed}, 20
  end

  test "a corrupt file is skipped by list and reported by get", %{dir: dir} do
    assert {:ok, _} = Chat.create(@first)
    File.write!(Path.join(dir, @second <> ".json"), "not json")

    log = capture_log(fn -> assert [%{id: @first}] = Chat.list() end)
    assert log =~ @second
    assert {:error, :corrupt} = Chat.get(@second)
    assert {:error, :corrupt} = Chat.update(@second, pinned: true)
    assert :ok = Chat.delete(@second)
  end

  test "ids that are not session ids never reach the filesystem", %{base: base, dir: dir} do
    File.mkdir_p!(base)
    outside = Path.join(base, "settings.json")
    File.write!(outside, "keep")

    bad = ["../settings", "agt-../x", "settings", @first <> "\n", "AGT-00000000000000A1", nil]

    for id <- bad do
      refute Chat.valid_id?(id)
      assert {:error, :invalid_id} = Chat.get(id)
      assert {:error, :invalid_id} = Chat.create(id)
      assert {:error, :invalid_id} = Chat.update(id, pinned: true)
      assert {:error, :invalid_id} = Chat.set_plugin(id, "dir:x", true)
      assert {:error, :invalid_id} = Chat.delete(id)
    end

    refute File.exists?(dir)
    assert File.read!(outside) == "keep"
  end
end
