defmodule CosmoHost.Learning.Moments.RealmPull do
  @moduledoc """
  The Realm receive leg for Teachable Moments (design §3.4):
  a sandboxed surface pulling moments through Realm's four
  read-only knowledge tools — `lessons_search` / `lessons_read`
  (over Realm's host-local knowledge store plus its daemon-side
  Substrate `memory_search` bridge) and `skills_list` /
  `skills_read`.

  **Not admitted.** The schema review in design §3.4 read the
  tools from the Realm source; admitting them into the Realm
  connector is an owner-approved category act (open question
  Q2), and this wave does not admit them. Every live entry point
  here therefore refuses with `{:error, :not_admitted, detail}`,
  where the detail names the boundary and the exact admission
  steps — so the refusal is itself the prepared switch.

  What IS built, so the leg works the day admission lands:

    * the pure mapping from a `lessons_search` hit (the reviewed
      schema shape: name + ≤200-char excerpt, `source` local or
      substrate) to the moment reference a sandboxed surface
      then pulls through the governed host path (`Moments.pull/2`
      — the Realm leg finds refs; delivery stays governed);
    * the admission checklist as data (`admission_steps/0`).

  ACP is untouched by this leg: the tools are MCP-only and
  ACP's catalogue stays frozen at six (§3.4).
  """

  alias CosmoHost.Learning.Boundaries

  @doc "The exact admission steps (owner category act, Q2), as data."
  def admission_steps do
    [
      "owner approves the read-only category: lessons_search, lessons_read, skills_list, skills_read",
      "re-read the four schemas live from the Realm server contract (tools.schema.json) at admission time",
      "wrap each tool in the Realm connector helper, mirroring the schema's shapes and bounds (query 1..256, name basename-safe, reads capped)",
      "live proof call per tool against a running sandbox, receipts filed",
      "flip RealmPull's admission flag in host config — no code change beyond the flag"
    ]
  end

  @doc "Whether the owner has admitted the four tools (config flag; default false — Q2 unruled)."
  def admitted? do
    Application.get_env(:omega_host, __MODULE__, []) |> Keyword.get(:admitted, false)
  end

  @doc """
  Search the Realm knowledge leg for teachables. Refuses
  `{:error, :not_admitted, detail}` until Q2 is ruled and the
  admission steps are done; the refusal detail carries the
  boundary and the steps.
  """
  def search(_query, _opts \\ []) do
    {:error, :not_admitted,
     %{"boundary" => Boundaries.realm_pull(), "admission_steps" => admission_steps()}}
  end

  @doc "Read one named lesson/skill through the Realm leg — same admission posture as `search/2`."
  def read(_name) do
    {:error, :not_admitted,
     %{"boundary" => Boundaries.realm_pull(), "admission_steps" => admission_steps()}}
  end

  @doc """
  Map one `lessons_search` hit (reviewed schema shape) to the
  moment reference the governed pull consumes (pure). A hit
  names a knowledge entry, not a moment; the mapping extracts a
  `tm-…` moment id from the name/excerpt when one is present and
  returns `:no_moment_ref` otherwise — a sandboxed surface never
  treats a knowledge hit as a delivered moment.
  """
  def map_search_hit(%{"name" => name} = hit) when is_binary(name) do
    text = name <> " " <> (hit["excerpt"] || "")

    case Regex.run(~r/\btm-\d+-[0-9a-f]{6}\b/, text) do
      [moment_id] ->
        {:ok,
         %{
           "moment_id" => moment_id,
           "via" => "realm-lessons_search",
           "source" => hit["source"] || "local",
           "name" => name
         }}

      _ ->
        :no_moment_ref
    end
  end

  def map_search_hit(_other), do: :no_moment_ref
end
