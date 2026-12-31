defmodule CosmoHost.Agent.Scheduler.IncidentsTest do
  use ExUnit.Case, async: false

  alias CosmoHost.Agent.Scheduler.Incidents
  alias CosmoHost.Agent.Scheduler.Store

  setup do
    case Store.Memory.start_link(nil) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
    end

    job = %{
      "id" => "job-#{System.unique_integer([:positive])}",
      "session_id" => "session-#{System.unique_integer([:positive])}"
    }

    %{job: job}
  end

  test "incidents are recorded per job and read back oldest first", %{job: job} do
    assert {:ok, []} = Incidents.list(Store.Memory, job["id"])

    assert :ok =
             Incidents.record(Store.Memory, job, "missed_catch_up",
               missed: 7,
               detail: "7 due occurrence(s) collapsed into one catch-up firing",
               at: 1_000
             )

    assert :ok =
             Incidents.record(Store.Memory, job, "failure",
               detail: "session_unavailable",
               failures: 1,
               at: 2_000
             )

    assert {:ok, [catch_up, failure]} = Incidents.list(Store.Memory, job["id"])
    assert catch_up["kind"] == "missed_catch_up"
    assert catch_up["missed"] == 7
    assert catch_up["job_id"] == job["id"]
    assert catch_up["session_id"] == job["session_id"]
    assert failure["kind"] == "failure"
    assert failure["failures"] == 1
  end

  test "for_session gathers a session's incidents across its jobs", %{job: job} do
    other = %{"id" => "job-other", "session_id" => job["session_id"]}

    :ok = Incidents.record(Store.Memory, job, "paused", detail: "paused", failures: 5, at: 500)
    :ok = Incidents.record(Store.Memory, other, "failed", detail: "failed", failures: 5, at: 400)

    assert {:ok, incidents} = Incidents.for_session(Store.Memory, job["session_id"])
    assert Enum.map(incidents, & &1["kind"]) == ["failed", "paused"]

    assert {:ok, []} = Incidents.for_session(Store.Memory, "no-such-session")
  end

  test "a job's record is capped, keeping the newest incidents", %{job: job} do
    for i <- 1..60 do
      :ok = Incidents.record(Store.Memory, job, "failure", detail: "f#{i}", failures: i, at: i)
    end

    assert {:ok, incidents} = Incidents.list(Store.Memory, job["id"])
    assert length(incidents) == 50
    assert hd(incidents)["detail"] == "f11"
    assert List.last(incidents)["detail"] == "f60"
  end

  test "note is best-effort and always returns :ok", %{job: job} do
    assert :ok = Incidents.note(Store.Memory, job, "failure", detail: "boom", failures: 1)
    assert {:ok, [_]} = Incidents.list(Store.Memory, job["id"])
  end
end
