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
