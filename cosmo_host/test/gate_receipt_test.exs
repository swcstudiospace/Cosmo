defmodule CosmoHost.GateReceiptTest do
  @moduledoc """
  A red `qua_gates_run` names what failed. The legs run for real against
  a throwaway Mix + Cargo project (via the `:app_root` override); the
  parser cases are excerpts of real ExUnit and cargo output.
  """
  use ExUnit.Case, async: false

  alias CosmoHost.{GateFailures, KeptTools}

  describe "through the connector's run_scoped path" do
    setup do
      root = build_red_fixture_app()
      previous = Application.get_env(:cosmo_host, :app_root)
      Application.put_env(:cosmo_host, :app_root, root)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:cosmo_host, :app_root, previous),
          else: Application.delete_env(:cosmo_host, :app_root)

        File.rm_rf!(root)
      end)
    end

    test "names the failing tests and carries no assertion text" do
      assert {:ok, envelope} = KeptTools.run_scoped("qua_gates_run", %{}, ["qua_gates_run"])
      result = envelope["result"]

      refute result["ok"]

      assert result["mix_test"]["failure_count"] == 1

      assert result["mix_test"]["failures"] == [
               %{
                 "name" => "goes red",
                 "module" => "GateFixture.RedTest",
                 "file" => "test/red_test.exs",
                 "line" => 3
               }
             ]

      assert result["cargo_test"]["failure_count"] == 1

      assert result["cargo_test"]["failures"] == [
               %{"name" => "red", "module" => "t", "file" => "src/lib.rs", "line" => 4}
             ]

      refute Jason.encode!(envelope) =~ "ASSERTION-SECRET"
    end
  end

  test "mix: tests, doctests and setup_all failures, ignoring header-like messages" do
    output = """
    Running ExUnit with seed: 0, max_cases: 96


      1) doctest F.a/0 (1) (F.ATest)
         test/a_test.exs:3
         Doctest failed

      2) test grp (x) adds (badly) -- really (F.ATest)
         test/a_test.exs:5
         ** (RuntimeError) boom
           9) test fake (Fake)
              test/fake_test.exs:1
         stacktrace:
           test/a_test.exs:8: (test)

      3) F.BTest: failure on setup_all callback, all tests have been invalidated
         ** (RuntimeError) nope
         stacktrace:
           test/a_test.exs:18: F.BTest.__ex_unit_setup_all_0/1
           test/a_test.exs:15: F.BTest.__ex_unit__/2


    Finished in 0.2 seconds (0.00s async, 0.2s sync)
    """

    assert [
             %{"name" => "doctest F.a/0 (1)", "module" => "F.ATest", "line" => 3},
             %{"name" => "grp (x) adds (badly) -- really", "module" => "F.ATest", "line" => 5},
             %{
               "name" => "setup_all",
               "module" => "F.BTest",
               "file" => "test/a_test.exs",
               "line" => 18
             }
           ] = GateFailures.mix(output)
  end

  test "cargo: every failed binary's list, located by its own panic" do
    output = """
    failures:

    ---- t::nopanic stdout ----
    note: test did not panic as expected at src/lib.rs:9:5
    ---- t::res stdout ----
    Error: "boom"


    failures:
        t::nopanic
        t::res

    test result: FAILED. 0 passed; 2 failed; 0 ignored

    failures:

    ---- integ stdout ----

    thread '<unnamed>' (3178141) panicked at tests/i.rs:2:36:
    inner

    thread 'integ' (3178140) panicked at tests/i.rs:7:60:
    outer


    failures:
        integ

    test result: FAILED. 0 passed; 1 failed; 0 ignored

    failures:

    ---- src/lib.rs - a (line 11) stdout ----
    Test executable failed (exit status: 101).


    failures:
        src/lib.rs - a (line 11)

    test result: FAILED. 0 passed; 1 failed; 0 ignored
    """

    assert GateFailures.cargo(output) == [
             %{"name" => "nopanic", "module" => "t", "file" => "src/lib.rs", "line" => 9},
             %{"name" => "res", "module" => "t", "file" => nil, "line" => nil},
             %{"name" => "integ", "module" => nil, "file" => "tests/i.rs", "line" => 7},
             %{
               "name" => "src/lib.rs - a (line 11)",
               "module" => nil,
               "file" => "src/lib.rs",
               "line" => 11
             }
           ]
  end

  defp build_red_fixture_app do
    root =
      Path.join(System.tmp_dir!(), "cosmo-gate-receipt-#{System.unique_integer([:positive])}")

    File.mkdir_p!(Path.join(root, "test"))
    File.mkdir_p!(Path.join(root, "native/cosmo_native/src"))

    File.write!(Path.join(root, "mix.exs"), """
    defmodule GateFixture.MixProject do
      use Mix.Project
      def project, do: [app: :gate_fixture, version: "0.1.0"]
      def application, do: [extra_applications: []]
    end
    """)

    File.write!(Path.join(root, "mix.lock"), "")
    File.write!(Path.join(root, "test/test_helper.exs"), "ExUnit.start()\n")

    File.write!(Path.join(root, "test/red_test.exs"), """
    defmodule GateFixture.RedTest do
      use ExUnit.Case, async: true
      test "goes red", do: assert(1 == 2, "ASSERTION-SECRET")
    end
    """)

    File.write!(Path.join(root, "native/cosmo_native/Cargo.toml"), """
    [package]
    name = "cosmo_native_gate_fixture"
    version = "0.1.0"
    edition = "2021"
    """)

    File.write!(Path.join(root, "native/cosmo_native/src/lib.rs"), """
    #[cfg(test)]
    mod t {
        #[test]
        fn red() { panic!("ASSERTION-SECRET"); }
    }
    """)

    root
  end
end
