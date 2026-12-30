defmodule CosmoHost.BootCheckTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  @moduletag :tmp_dir

  test "names missing or empty credential files and passes readable ones", %{tmp_dir: tmp} do
    good = Path.join(tmp, "token")
    empty = Path.join(tmp, "empty")
    File.write!(good, "secret\n")
    File.write!(empty, "")
    blank = Path.join(tmp, "blank")
    File.write!(blank, "\n  \n")

    log =
      capture_log(fn ->
        assert ["empty one", "blank one", "absent one"] =
                 CosmoHost.BootCheck.run([
                   {"good one", good},
                   {"empty one", empty},
                   {"blank one", blank},
                   {"absent one", Path.join(tmp, "absent")}
                 ])
      end)

    assert log =~ "missing or unreadable"
    refute log =~ "secret"
  end

  test "says at boot that the configured workspace is refused", %{tmp_dir: tmp} do
    previous =
      for key <- [:agent_workspace, :agent_journal_dir],
          do: {key, Application.fetch_env(:cosmo_host, key)}

    on_exit(fn ->
      Enum.each(previous, fn
        {key, {:ok, value}} -> Application.put_env(:cosmo_host, key, value)
        {key, :error} -> Application.delete_env(:cosmo_host, key)
      end)
    end)

    Application.put_env(:cosmo_host, :agent_workspace, tmp)
    Application.put_env(:cosmo_host, :agent_journal_dir, Path.join(tmp, "journal"))

    assert capture_log(fn -> CosmoHost.BootCheck.run([]) end) =~ "is refused"
  end
end
