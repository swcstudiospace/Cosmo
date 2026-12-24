defmodule CosmoHost.Forge.TrialTest do
  use ExUnit.Case, async: true

  alias CosmoHost.Forge.Trial

  @moduletag :tmp_dir

  defp candidate(dir, body) do
    file = Path.join(dir, "probe.ex")

    File.write!(file, """
    defmodule CosmoHost.ForgedTrialProbe do
      def __forge__, do: %{"name" => "probe"}
      #{body}
    end
    """)

    file
  end

  test "returns the tool's result without loading it into the host", %{tmp_dir: tmp} do
    file = candidate(tmp, "def run(%{\"n\" => n}), do: {:ok, %{\"double\" => n * 2}}")

    assert {:ok, %{"double" => 42}} = Trial.run(file, "probe", %{"n" => 21})
    refute Code.ensure_loaded?(CosmoHost.ForgedTrialProbe)
  end

  test "a candidate cannot read host files", %{tmp_dir: tmp} do
    secret = Path.join(tmp, "secret")
    File.write!(secret, "operator-token")

    file =
      candidate(
        tmp,
        "def run(_), do: {:ok, %{\"read\" => inspect(File.read(#{inspect(secret)}))}}"
      )

    assert {:ok, %{"read" => read}} = Trial.run(file, "probe", %{})
    refute read =~ "operator-token"
  end

  test "runs nothing unless a module declares the artefact", %{tmp_dir: tmp} do
    file = candidate(tmp, "def run(_), do: {:ok, %{}}")

    assert {:error, "forged tool" <> _} = Trial.run(file, "another", %{})
  end

  test "fails closed without bubblewrap", %{tmp_dir: tmp} do
    file = candidate(tmp, "def run(_), do: {:ok, %{}}")

    assert {:error, "trial sandbox unavailable" <> _} = Trial.run(file, "probe", %{}, bwrap: nil)
  end
end
