defmodule CosmoHost.Cognitiveos.SpecCarryTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Skills

  # Every clause of both vendored specifications is served by `skill_read`.
  test "each spec section is carried, verified, by exactly one spec skill" do
    assert {:ok, entries} = Skills.list()
    specs = Enum.filter(entries, &String.starts_with?(&1["id"], "quantum-rainforest/qr-spec-"))

    bodies =
      for %{"id" => id, "sha256" => sha256} <- specs do
        assert {:ok, %{"content" => content}} = Skills.read(id)
        assert Skills.sha256(content) == sha256
        # The tool result cap applies to the file as an escaped JSON string.
        assert byte_size(Jason.encode!(content)) < 65_536

        {id, content |> Jason.decode!() |> Map.fetch!("body") |> Map.values()}
      end

    for kernel <- ~w(cognitiveos spacetime) do
      spec = File.read!(Application.app_dir(:cosmo_host, "priv/spec/#{kernel}/SPEC.md"))
      [_preamble | sections] = Regex.split(~r/^(?=## )/m, spec)
      assert sections != []

      for section <- sections do
        text = String.trim_trailing(section)

        carriers =
          for {id, texts} <- bodies, body <- texts, String.contains?(body, text), do: id

        assert [_one] = carriers, "#{kernel}: #{hd(String.split(section, "\n"))}"
      end
    end
  end
end
