defmodule CosmoHost.Forge.Trial do
  @moduledoc """
  Shadow trials of a forged tool run in the jail (`CosmoHost.Forge.Sandbox`):
  candidate code is compiled into the host VM only once an operator has
  promoted it. Arguments go in as an Erlang term; the result comes back as JSON,
  which is all the jailed code can send.
  """

  alias CosmoHost.Forge.Sandbox

  @timeout_s 30

  @runner ~S"""
  [name] = System.argv()
  modules = "candidate.ex" |> Code.compile_file() |> Enum.map(&elem(&1, 0))

  tool =
    Enum.find(modules, fn module ->
      function_exported?(module, :__forge__, 0) and module.__forge__()["name"] == name
    end) || raise "no module declares the forged tool #{name}"

  args = "args.etf" |> File.read!() |> :erlang.binary_to_term()

  result =
    try do
      case tool.run(args) do
        {:ok, map} when is_map(map) -> %{"ok" => map}
        {:error, reason} -> %{"error" => if(is_binary(reason), do: reason, else: inspect(reason))}
        other -> %{"error" => "forged tool returned a non-contract shape: #{inspect(other)}"}
      end
    rescue
      error -> %{"error" => "forged tool raised: #{Exception.message(error)}"}
    end

  File.write!("result.json", JSON.encode!(result))
  """

  @spec run(Path.t(), String.t(), map(), keyword()) :: {:ok, map()} | {:error, String.t()}
  def run(file, artefact_id, args, opts \\ []) do
    if match?({:ok, %File.Stat{type: :regular}}, File.lstat(file)) do
      dir = Path.join(System.tmp_dir!(), "cosmo-trial-" <> unique())
      File.mkdir_p!(dir)

      try do
        in_jail(dir, file, artefact_id, args, opts)
      after
        File.rm_rf(dir)
      end
    else
      {:error, "forged artefact file not found: #{file}"}
    end
  end

  defp in_jail(dir, file, artefact_id, args, opts) do
    File.cp!(file, Path.join(dir, "candidate.ex"))
    File.write!(Path.join(dir, "args.etf"), :erlang.term_to_binary(args))
    File.write!(Path.join(dir, "runner.exs"), @runner)

    case Sandbox.run("elixir", ["runner.exs", artefact_id], dir, @timeout_s, opts) do
      {:ok, _output} -> result(Path.join(dir, "result.json"))
      {:error, :unavailable} -> {:error, "trial sandbox unavailable; nothing was run"}
      {:error, reason} -> {:error, "forged tool failed in the trial sandbox: #{inspect(reason)}"}
    end
  end

  # The candidate controls this file: a symlink is not followed, and only the
  # two result shapes are accepted.
  defp result(path) do
    with {:ok, %{type: :regular, size: size}} when size <= 1_048_576 <- File.lstat(path),
         {:ok, contents} <- File.read(path),
         {:ok, decoded} <- Jason.decode(contents) do
      case decoded do
        %{"ok" => map} when is_map(map) -> {:ok, map}
        %{"error" => reason} when is_binary(reason) -> {:error, reason}
        _ -> {:error, "forged tool returned an unreadable result"}
      end
    else
      _ -> {:error, "forged tool returned an unreadable result"}
    end
  end

  defp unique, do: :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
end
