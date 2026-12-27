defmodule CosmoHost.GateFailures do
  @moduledoc """
  Names the failing tests in a gate run's output, for the
  `qua_gates_run` receipt.

  Only names and locations are read from the runners' own failure
  reports: no assertion text, values or environment.
  """

  # ExUnit: exactly two spaces before the number. Assertion text and
  # stacktraces are indented further, so they cannot pose as a header.
  @test_header ~r/^  \d+\) (.+) \(([A-Z][\w.]*)\)$/
  @setup_all_header ~r/^  \d+\) ([A-Z][\w.]*): failure on setup_all callback/
  @location ~r/^     (\S+\.exs?):(\d+)$/
  @frame ~r/^       (\S+\.exs):(\d+):/

  # Cargo: the closing name list of one test binary.
  @cargo_list ~r/^failures:\n((?:    .+\n)+)\n*\z/m
  @panic ~r/^thread '(.+)'(?: \(\d+\))? panicked at ([^\s']+\.rs):(\d+):\d+:$/m
  @no_panic ~r/^note: test did not panic as expected at ([^\s']+\.rs):(\d+):\d+$/m
  @doctest ~r/^(\S+) - .*\(line (\d+)\)/

  @doc "Failures reported by `mix test`, in output order."
  def mix(output), do: output |> String.split("\n") |> mix_lines()

  @doc "Failures reported by `cargo test`, in output order."
  def cargo(output) do
    output
    |> String.split(~r/^test result:/m)
    |> Enum.flat_map(&cargo_binary/1)
  end

  defp mix_lines([]), do: []

  defp mix_lines([line | rest]) do
    cond do
      header = Regex.run(@test_header, line) ->
        [_, name, module] = header

        case rest |> List.first("") |> location(@location) do
          nil ->
            mix_lines(rest)

          at ->
            [failure(String.replace_prefix(name, "test ", ""), module, at) | mix_lines(rest)]
        end

      header = Regex.run(@setup_all_header, line) ->
        [_, module] = header

        # No location line here: take the first test-file stack frame.
        at =
          rest
          |> Enum.take_while(&(&1 == "" or String.starts_with?(&1, "     ")))
          |> Enum.find_value(&location(&1, @frame))

        [failure("setup_all", module, at) | mix_lines(rest)]

      true ->
        mix_lines(rest)
    end
  end

  defp location(line, pattern) do
    case Regex.run(pattern, line) do
      [_, file, number] -> {file, String.to_integer(number)}
      nil -> nil
    end
  end

  defp cargo_binary(section) do
    case Regex.run(@cargo_list, section) do
      [_, list] ->
        for "    " <> name <- String.split(list, "\n") do
          {module, short} = cargo_name(name)
          failure(short, module, cargo_location(section, name))
        end

      nil ->
        []
    end
  end

  defp cargo_name(name) do
    parts = String.split(name, "::")

    if Regex.match?(@doctest, name) or length(parts) == 1 do
      {nil, name}
    else
      {path, [short]} = Enum.split(parts, -1)
      {Enum.join(path, "::"), short}
    end
  end

  # A doctest names its own location; other tests are located by the
  # panic in their captured block, preferring the test's own thread.
  defp cargo_location(section, name) do
    case Regex.run(@doctest, name) do
      [_, file, number] -> {file, String.to_integer(number)}
      nil -> panic_location(cargo_block(section, name), name)
    end
  end

  defp cargo_block(section, name) do
    case :binary.split(section, "---- #{name} stdout ----\n") do
      [_, rest] -> rest |> :binary.split(["\n---- ", "\nfailures:\n"]) |> hd()
      [_] -> ""
    end
  end

  defp panic_location(block, name) do
    panics = Regex.scan(@panic, block)

    case Enum.find(panics, List.first(panics), &match?([_, ^name, _, _], &1)) do
      [_, _thread, file, number] ->
        {file, String.to_integer(number)}

      nil ->
        case Regex.run(@no_panic, block) do
          [_, file, number] -> {file, String.to_integer(number)}
          nil -> nil
        end
    end
  end

  defp failure(name, module, at) do
    {file, line} = at || {nil, nil}
    %{"name" => name, "module" => module, "file" => file, "line" => line}
  end
end
