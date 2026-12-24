defmodule CosmoHost.BootCheckTest do
  use ExUnit.Case, async: true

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
end
