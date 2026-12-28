# Origin: wanda
defmodule CosmoHost.Agent.Guests.Runner do
  @moduledoc false
  # Follows one command of `CosmoHost.Agent.Jobs` in a guest, as an executor job, and tells the
  # runner of jobs what it writes and how it ends. It is linked to that runner; the guest's client
  # ends the job if this process dies before the job does.

  alias CosmoHost.Agent.Guests.Client

  # How long one wait gathers output before what there is is passed on.
  @poll_ms 1_000
  # The most the jobs' ring keeps of a stream.
  @max_bytes 262_144
  @max_job_ms 86_400_000
  @kill_ms 10_000
  # The names the executor gives signals, in the order of their numbers from 1.
  @signals [
    "hangup",
    "interrupt",
    "quit",
    "illegal instruction",
    "trace/breakpoint trap",
    "aborted",
    "bus error",
    "floating point exception",
    "killed",
    "user defined signal 1",
    "segmentation fault",
    "user defined signal 2",
    "broken pipe",
    "alarm clock",
    "terminated",
    "stack fault",
    "child exited",
    "continued",
    "stopped (signal)",
    "stopped",
    "stopped (tty input)",
    "stopped (tty output)",
    "urgent I/O condition",
    "CPU time limit exceeded",
    "file size limit exceeded",
    "virtual timer expired",
    "profiling timer expired",
    "window changed",
    "I/O possible",
    "power failure",
    "bad system call"
  ]

  @spec run(pid(), String.t(), pid(), String.t(), String.t(), pos_integer()) :: :ok
  def run(jobs, id, guest, owner, command, timeout_ms) do
    fields = %{
      "argv" => ["/bin/sh", "-c", command],
      "timeout_ms" => min(timeout_ms, @max_job_ms),
      "owner" => owner
    }

    case Client.request(guest, "job_start", fields, timeout: 20_000) do
      {:ok, %{"job" => job}} ->
        send(jobs, {:guest_started, id, {:ok, job}})
        follow(jobs, id, guest, %{"job" => job, "owner" => owner}, 0, 0)

      {:ok, _other} ->
        send(jobs, {:guest_started, id, {:error, "the guest gave an answer that cannot be read"}})
        :ok

      {:error, code, message} ->
        send(jobs, {:guest_started, id, {:error, "#{code}: #{message}; nothing was run"}})
        :ok
    end
  end

  defp follow(jobs, id, guest, job, stdout_from, stderr_from) do
    fields =
      Map.merge(job, %{
        "stdout_from" => stdout_from,
        "stderr_from" => stderr_from,
        "timeout_ms" => @poll_ms,
        "max_output_bytes" => @max_bytes
      })

    collect = fn name, data, acc -> [{name, data} | acc] end

    case Client.stream(guest, "job_wait", fields, [], collect, timeout: @poll_ms + 30_000) do
      {{:ok,
        %{
          "state" => state,
          "more" => more,
          "stdout_next" => stdout_next,
          "stderr_next" => stderr_next,
          "stdout_lost" => stdout_lost,
          "stderr_lost" => stderr_lost
        } = result}, chunks} ->
        lost = %{stdout: stdout_lost, stderr: stderr_lost}
        send(jobs, {:guest_output, id, lost, Enum.reverse(chunks)})

        if state == "exited" and not more do
          send(jobs, {:guest_done, id, outcome(result)})
          :ok
        else
          follow(jobs, id, guest, job, stdout_next, stderr_next)
        end

      {{:ok, _other}, _chunks} ->
        lost(jobs, id, guest, job, "the guest gave an answer that cannot be read")

      {{:error, code, message}, _chunks} ->
        lost(jobs, id, guest, job, "#{code}: #{message}")
    end
  end

  # Nothing follows the job any more, so it must not go on: it is ended before it is reported. One
  # in a guest that cannot be asked ends with its executor, at the next attachment.
  defp lost(jobs, id, guest, job, why) do
    _ = Client.request(guest, "job_kill", job, timeout: @kill_ms)
    send(jobs, {:guest_done, id, {:lost, why}})
    :ok
  end

  defp outcome(%{"timed_out" => true}), do: :timeout
  defp outcome(%{"killed" => true}), do: :killed
  defp outcome(%{"exit_code" => code}) when is_integer(code) and code >= 0, do: {:exit, code}
  # Ended by a signal that it did not get from a timeout or a kill: 128 and its number, as a shell
  # and the host's jail give it. The executor names it, or says "signal N".
  defp outcome(%{"signal" => "signal " <> number}), do: {:exit, 128 + String.to_integer(number)}

  defp outcome(%{"signal" => name}) when name in @signals,
    do: {:exit, 129 + Enum.find_index(@signals, &(&1 == name))}

  # An end that the executor does not know: neither an exit code nor a signal.
  defp outcome(_result), do: {:lost, "the guest does not know how the command ended"}
end
