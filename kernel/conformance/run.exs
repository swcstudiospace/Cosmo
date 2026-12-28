# Drives a kernel port binary over its framed protocol and checks every answer:
#
#     elixir run.exs --port <binary> [--qemu] <vectors or transcripts...>
#
# Frames are a 4-byte big-endian length followed by one JSON object. See kernel/README.md.

defmodule Cosmo.Kernel.Conformance do
  @moduledoc """
  Replays conformance files against a port binary, the Rattle proof core or its Rust twin.

  Two formats are read, both JSON Lines with `#` comments and blank lines ignored:

    * turn transcripts: `{"in": frame}` lines, each followed by the `{"out": frame}` lines that
      the core must answer with, exactly and in order. One process plays one transcript.
    * step vectors: `{"name", "machine", "steps": [{"event", ..., "expect"}]}`. Each case starts
      with a `RESET`; every field of `expect` must equal the same field of the reply. A step
      `{"raw", "expect"}` sends the string `raw` as the whole payload, for malformed requests.

  A file of `{"event", "effects"}` lines is the fixture of an in-process harness and names no
  wire protocol, so it is reported as skipped.
  """

  @usage "usage: elixir run.exs --port <binary> [--qemu] <vectors or transcripts...>"
  @run_id "run-1"
  @reply_timeout_ms 30_000

  @typep command :: {Path.t(), [String.t()]}
  @typep result :: {:pass, String.t()} | {:fail | :skip, String.t(), String.t()}

  @doc "Runs the command line and returns the exit status: 0 passed, 1 failed, 2 misused."
  @spec main([String.t()]) :: 0 | 1 | 2
  def main(argv) do
    # A port that dies while being written to must be reported, not kill this process.
    Process.flag(:trap_exit, true)

    with {opts, [_ | _] = files, []} <-
           OptionParser.parse(argv, strict: [port: :string, qemu: :boolean]),
         {:ok, command} <- command(opts) do
      files |> Enum.flat_map(&run_file(command, &1)) |> report()
    else
      {:error, reason} -> misuse(reason)
      _ -> misuse(@usage)
    end
  end

  defp misuse(reason) do
    IO.puts(:stderr, reason)
    2
  end

  @spec command(keyword()) :: {:ok, command()} | {:error, String.t()}
  defp command(opts) do
    with {:ok, binary} <- Keyword.fetch(opts, :port),
         path = Path.expand(binary),
         true <- File.regular?(path) do
      if opts[:qemu], do: under_qemu(path), else: {:ok, {path, []}}
    else
      :error -> {:error, @usage}
      false -> {:error, "no port binary at #{opts[:port]}"}
    end
  end

  defp under_qemu(path) do
    case System.find_executable("qemu-x86_64") do
      nil -> {:error, "--qemu needs qemu-x86_64 on PATH"}
      qemu -> {:ok, {qemu, ["-cpu", "max", path]}}
    end
  end

  @spec run_file(command(), Path.t()) :: [result()]
  defp run_file(command, file) do
    case load(file) do
      {:ok, {:transcript, steps}} -> [run_transcript(command, file, steps)]
      {:ok, {:vectors, cases}} -> run_cases(command, file, cases)
      {:ok, :fixture} -> [{:skip, file, "in-process harness fixture, not a port transcript"}]
      {:error, reason} -> [{:fail, file, reason}]
    end
  end

  ## Reading

  defp load(file) do
    case File.read(file) do
      {:ok, text} -> with {:ok, lines} <- parse(text), do: classify(lines)
      {:error, posix} -> {:error, List.to_string(:file.format_error(posix))}
    end
  end

  # Every line that is neither blank nor a comment, as {line number, text, object}.
  defp parse(text) do
    text
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.reduce_while([], fn {line, number}, lines ->
      case String.trim(line) do
        "" ->
          {:cont, lines}

        "#" <> _ ->
          {:cont, lines}

        line ->
          case decode(line) do
            {:ok, %{} = object} -> {:cont, [{number, line, object} | lines]}
            _ -> {:halt, {:error, "line #{number}: not a JSON object"}}
          end
      end
    end)
    |> case do
      {:error, _} = error -> error
      [] -> {:error, "no steps"}
      lines -> {:ok, Enum.reverse(lines)}
    end
  end

  defp classify([{_, _, first} | _] = lines) do
    cond do
      Map.has_key?(first, "steps") -> vectors(lines)
      Map.has_key?(first, "in") or Map.has_key?(first, "out") -> transcript(lines)
      Enum.all?(lines, &fixture_line?/1) -> {:ok, :fixture}
      true -> {:error, "unrecognised format"}
    end
  end

  defp fixture_line?({_, _, object}) do
    match?(%{"event" => _, "effects" => _}, object) and map_size(object) == 2
  end

  defp vectors(lines) do
    lines
    |> Enum.reduce_while([], fn
      {number, _, %{"name" => name, "machine" => machine, "steps" => [_ | _] = steps}}, cases ->
        if Enum.all?(steps, &step?/1) do
          {:cont, [{number, name, machine, steps} | cases]}
        else
          {:halt, {:error, "line #{number}: every step needs an event and a non-empty expect"}}
        end

      {number, _, _}, _ ->
        {:halt, {:error, "line #{number}: a case needs a name, a machine and steps"}}
    end)
    |> case do
      {:error, _} = error -> error
      cases -> {:ok, {:vectors, Enum.reverse(cases)}}
    end
  end

  defp step?(%{"event" => _, "expect" => %{} = expect}), do: map_size(expect) > 0
  defp step?(%{"raw" => raw, "expect" => %{} = expect}) when is_binary(raw), do: map_size(expect) > 0
  defp step?(_), do: false

  # Groups a transcript into exchanges: one "in" frame and the "out" frames that follow it.
  # The members of the "in" object are kept as written, so repeated names and escapes in the
  # arguments reach the core unchanged.
  defp transcript(lines) do
    lines
    |> Enum.reduce_while([], fn
      {number, line, %{"in" => %{"type" => _, "body" => _} = frame} = object}, steps
      when map_size(object) == 1 ->
        case Regex.run(~r/\A\{\s*"in"\s*:\s*\{(.*)\}\s*\}\z/s, line, capture: :all_but_first) do
          [members] ->
            step = %{line: number, members: members, run_id: frame["run_id"], expect: []}
            {:cont, [step | steps]}

          nil ->
            {:halt, {:error, "line #{number}: write the step as {\"in\":{...}}"}}
        end

      {_, _, %{"out" => %{"type" => _, "body" => _} = frame} = object}, [step | steps]
      when map_size(object) == 1 ->
        {:cont, [%{step | expect: [frame | step.expect]} | steps]}

      {number, _, _}, _ ->
        {:halt, {:error, "line #{number}: neither an \"in\" step nor an \"out\" that follows one"}}
    end)
    |> case do
      {:error, _} = error ->
        error

      steps ->
        steps =
          steps
          |> Enum.reverse()
          |> Enum.map(fn step -> %{step | expect: Enum.reverse(step.expect)} end)

        {:ok, {:transcript, steps}}
    end
  end

  ## Turn transcripts

  defp run_transcript(command, file, steps) do
    port = open(command)

    result =
      steps
      |> Enum.with_index()
      |> Enum.reduce_while({:ok, 0}, fn {step, seq}, {:ok, written} ->
        case exchange(port, step, seq, written) do
          {:ok, written} -> {:cont, {:ok, written}}
          {:error, reason} -> {:halt, {:error, step.line, reason}}
        end
      end)

    close(port)

    case result do
      {:ok, _} -> {:pass, file}
      {:error, line, reason} -> {:fail, "#{file}:#{line}", reason}
    end
  end

  # The core does not say how many frames answer an event, so an `echo`, which it returns byte
  # for byte after them, marks their end. `written` counts the frames the core wrote itself.
  defp exchange(port, step, seq, written) do
    marker = envelope(seq, nil, ~s("type":"echo","body":{}))

    with :ok <- send_frame(port, envelope(seq, step.run_id, step.members)),
         :ok <- send_frame(port, marker),
         {:ok, frames} <- receive_until(port, marker, []),
         {:ok, actual, written} <- unwrap(frames, step.run_id || @run_id, written, []) do
      if actual === step.expect do
        {:ok, written}
      else
        {:error, "expected #{json(step.expect)}, got #{json(actual)}"}
      end
    end
  end

  # A frame carries its own run_id only where the transcript wants another run's.
  defp envelope(seq, run_id, members) do
    run = if run_id, do: "", else: ~s("run_id":"#{@run_id}",)
    IO.iodata_to_binary([~s({"v":1,"seq":#{seq},), run, members, "}"])
  end

  defp receive_until(port, marker, frames) do
    case receive_frame(port) do
      {:ok, ^marker} -> {:ok, Enum.reverse(frames)}
      {:ok, frame} -> receive_until(port, marker, [frame | frames])
      {:error, _} = error -> error
    end
  end

  # Checks each reply's envelope and keeps what the transcript states: its type and body.
  defp unwrap([], _run_id, seq, replies), do: {:ok, Enum.reverse(replies), seq}

  defp unwrap([frame | frames], run_id, seq, replies) do
    case decode(frame) do
      {:ok,
       %{"v" => 1, "seq" => ^seq, "run_id" => ^run_id, "type" => type, "body" => body} = reply}
      when map_size(reply) == 5 ->
        unwrap(frames, run_id, seq + 1, [%{"type" => type, "body" => body} | replies])

      _ ->
        {:error, "bad envelope (want v 1, seq #{seq}, run_id #{run_id}): #{inspect(frame)}"}
    end
  end

  ## Step vectors

  # One process serves the file, so that RESET is exercised between cases; a failed case gets
  # a fresh one, so that it cannot fail the cases after it.
  defp run_cases(command, file, cases) do
    {results, port} =
      Enum.map_reduce(cases, open(command), fn {line, name, machine, steps}, port ->
        label = "#{file}:#{line} #{name} (#{machine})"

        case run_case(port, machine, steps) do
          :ok ->
            {{:pass, label}, port}

          {:error, reason} ->
            close(port)
            {{:fail, label, reason}, open(command)}
        end
      end)

    close(port)
    results
  end

  defp run_case(port, machine, steps) do
    case ask(port, %{"machine" => machine, "event" => "RESET"}) do
      {:ok, %{"error" => error}} -> {:error, "RESET refused: #{error}"}
      {:ok, _} -> run_steps(port, machine, steps)
      {:error, reason} -> {:error, "RESET: #{reason}"}
    end
  end

  defp run_steps(port, machine, steps) do
    steps
    |> Enum.with_index(1)
    |> Enum.reduce_while(:ok, fn {step, index}, :ok ->
      {expect, request} = Map.pop!(step, "expect")

      with {:ok, reply} <- ask_step(port, machine, request),
           :ok <- match_fields(expect, reply) do
        {:cont, :ok}
      else
        {:error, reason} ->
          {:halt, {:error, "step #{index} #{request["event"] || "raw"}: #{reason}"}}
      end
    end)
  end

  # A "raw" step sends its string as the payload, for requests that cannot be written as a step.
  defp ask_step(port, _machine, %{"raw" => raw}), do: ask_frame(port, raw)
  defp ask_step(port, machine, request), do: ask(port, Map.put(request, "machine", machine))

  defp ask(port, request), do: ask_frame(port, json(request))

  defp ask_frame(port, payload) do
    with :ok <- send_frame(port, payload),
         {:ok, frame} <- receive_frame(port) do
      case decode(frame) do
        {:ok, %{} = reply} -> {:ok, reply}
        _ -> {:error, "reply is not a JSON object: #{inspect(frame)}"}
      end
    end
  end

  defp match_fields(expect, reply) do
    if Enum.all?(expect, fn {key, value} -> match?(%{^key => ^value}, reply) end) do
      :ok
    else
      {:error, "expected #{json(expect)}, got #{json(reply)}"}
    end
  end

  ## Port and JSON

  defp open({executable, args}) do
    Port.open({:spawn_executable, executable}, [:binary, :exit_status, {:packet, 4}, args: args])
  end

  defp send_frame(port, frame) do
    Port.command(port, frame)
    :ok
  rescue
    ArgumentError -> {:error, "the port has closed"}
  end

  defp receive_frame(port) do
    receive do
      {^port, {:data, frame}} -> {:ok, frame}
      {^port, {:exit_status, status}} -> {:error, "the port exited with status #{status}"}
    after
      @reply_timeout_ms -> {:error, "no reply within #{div(@reply_timeout_ms, 1000)} s"}
    end
  end

  defp close(port) do
    Port.close(port)
  rescue
    # It already closed because the program exited.
    ArgumentError -> true
  end

  defp decode(binary) do
    {:ok, :json.decode(binary)}
  catch
    :error, reason -> {:error, reason}
  end

  defp json(term), do: term |> :json.encode() |> IO.iodata_to_binary()

  ## Report

  @spec report([result()]) :: 0 | 1
  defp report(results) do
    Enum.each(results, fn
      {:pass, _} -> :ok
      {:skip, name, reason} -> IO.puts("SKIP #{name}: #{reason}")
      {:fail, name, reason} -> IO.puts(:stderr, "FAIL #{name}: #{reason}")
    end)

    counts = Enum.frequencies_by(results, &elem(&1, 0))
    %{pass: passed, fail: failed, skip: skipped} = Map.merge(%{pass: 0, fail: 0, skip: 0}, counts)
    IO.puts("#{passed} passed, #{failed} failed, #{skipped} skipped")

    # A run that checked nothing is not a pass.
    if failed == 0 and passed > 0, do: 0, else: 1
  end
end

System.halt(Cosmo.Kernel.Conformance.main(System.argv()))
