defmodule CosmoHost.Storefront.Compliance do
  @moduledoc """
  The AU mandatory-standards checklist (DESIGN §3.3): per product
  class, per product — a product can hit several classes at once.
  Every item of every applicable class needs `pass` + an evidence
  reference + a date before a candidate in that class can land; a
  failing item holds the candidate.

  Recording facts is human work; evaluating them against the class
  definitions is the compliance crate's. This context owns the
  records (`storefront_compliance_checks`) and the hold.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Storefront.{Ledger, Native, Nodes, Scope}

  defp unique_id(prefix),
    do: prefix <> "-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)

  defp now, do: Continuum.iso_now()
  defp actor(args), do: args["actor"] || "storefront"

  defp req_string(args, name) do
    case args[name] do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, "#{name} must be a non-empty string"}
    end
  end

  @doc "The §3.3 checklist template (class → items) from the compliance crate."
  def template do
    case Native.Compliance.checklist_template() |> Native.decode() do
      {:ok, template} -> template
      {:error, _} -> %{}
    end
  end

  @doc "The classes the template defines."
  def classes, do: template() |> Map.keys() |> Enum.sort()

  @doc """
  Run/record the checklist for a candidate (`store_compliance_check`).
  Supplied items are recorded as immutable check rows; the verdict
  is computed over the full item set of the candidate's classes —
  unrecorded items are `not_checked`, so a partial recording is
  `incomplete`, never a pass. A failing item holds the node.
  """
  def check(args) do
    with {:ok, candidate_id} <- req_string(args, "candidate_id"),
         {:ok, candidate} <- fetch_candidate(candidate_id),
         :ok <- validate_items(args),
         :ok <- validate_classes(args) do
      # The verdict is computed over the UNION of the candidate's
      # recorded classes and any caller-supplied classes — a
      # caller-supplied subset must never narrow the checklist
      # (the candidate record carries the authoritative classes).
      classes = Enum.uniq((candidate["classes"] || []) ++ (args["classes"] || []))
      checker = args["checker"] || actor(args)

      # F-129: rows carry the per-candidate stream seq — the
      # verdict's "latest row per item" must be decided by record
      # order, not by millisecond timestamps, which tie when a
      # fail and its correction land in the same millisecond
      # (observed as a flaky verdict in CI on the W6 dry run).
      base_seq = Ledger.next_seq("storefront_compliance_checks", "candidate_id", candidate_id)

      recorded =
        Enum.with_index(args["items"] || [], fn item, index ->
          row = %{
            "check_id" => unique_id("chk"),
            "seq" => base_seq + index,
            "candidate_id" => candidate_id,
            "asin" => candidate["asin"],
            "class" => item["class"],
            "standard_ref" => item["standard_ref"] || item["class"],
            "item" => item["item"],
            "result" => item["result"],
            "evidence_ref" => item["evidence_ref"],
            "checked_at" => now(),
            "checker" => checker
          }

          {:ok, _} = Ledger.insert("storefront_compliance_checks", row)
          row
        end)

      {verdict, failing, missing} = verdict_for(candidate_id, classes)

      if verdict == "fail" do
        reason = "mandatory-standard failure: #{hd(failing)}"

        case Nodes.transition(candidate["node_id"], %{"type" => "HOLD", "reason" => reason}) do
          {:ok, _} -> Scope.set_stage(candidate_id, "held")
          _ -> :ok
        end
      end

      {:ok,
       %{
         "tool" => "store_compliance_check",
         "ok" => true,
         "candidate_id" => candidate_id,
         "classes" => classes,
         "recorded" => recorded,
         "verdict" => verdict,
         "failing" => failing,
         "missing" => missing
       }}
    end
  end

  # F-103: malformed `items`/`classes` shapes refuse with a named
  # structured error — a non-list items argument or a non-map item
  # must never raise Protocol.UndefinedError/BadMapError inside
  # the tool call.
  defp validate_items(args) do
    case args["items"] do
      nil ->
        :ok

      items when is_list(items) ->
        if Enum.all?(items, fn item ->
             is_map(item) and is_binary(item["class"]) and String.trim(item["class"]) != "" and
               is_binary(item["item"]) and String.trim(item["item"]) != "" and
               is_binary(item["result"]) and String.trim(item["result"]) != ""
           end) do
          :ok
        else
          {:error,
           "items_malformed: every compliance item must be an object with non-blank string class, item and result (F-103/F-126)"}
        end

      _ ->
        {:error, "items_malformed: items must be a list of item objects (F-103)"}
    end
  end

  defp validate_classes(args) do
    case args["classes"] do
      nil ->
        :ok

      classes when is_list(classes) ->
        if Enum.all?(classes, &is_binary/1) do
          :ok
        else
          {:error, "classes_malformed: classes must be a list of class name strings (F-103)"}
        end

      _ ->
        {:error, "classes_malformed: classes must be a list of class name strings (F-103)"}
    end
  end

  defp fetch_candidate(candidate_id) do
    case Scope.candidate_record(candidate_id) do
      nil -> {:error, "not_found: no candidate #{candidate_id}"}
      record -> {:ok, record}
    end
  end

  @doc """
  The checklist verdict over a candidate's recorded items for the
  given classes: `{verdict, failing, missing}` with verdict in
  `pass | fail | incomplete | not_applicable` (no classes).
  """
  def verdict_for(_candidate_id, []), do: {"not_applicable", [], []}

  def verdict_for(candidate_id, classes) do
    template = template()

    # Fail closed on unknown classes: a class with no template
    # yields an empty item list, which the crate would evaluate as
    # a pass — a misspelled mandatory class must be `incomplete`,
    # never a silent pass. But an unknown class must not downgrade
    # a recorded FAIL for a known class either: the known classes
    # are evaluated first, and a fail stands.
    unknown = Enum.reject(classes, fn class -> Map.has_key?(template, class) end)
    known = classes -- unknown

    {verdict, failing, missing} = verdict_over_template(candidate_id, known, template)

    cond do
      unknown == [] ->
        {verdict, failing, missing}

      verdict == "fail" ->
        {"fail", failing,
         missing ++
           Enum.map(unknown, fn class ->
             "unknown mandatory class #{class} — no checklist template"
           end)}

      true ->
        {"incomplete", failing,
         missing ++
           Enum.map(unknown, fn class ->
             "unknown mandatory class #{class} — no checklist template; fail closed"
           end)}
    end
  end

  defp verdict_over_template(candidate_id, classes, template) do
    recorded =
      Ledger.filter("storefront_compliance_checks", fn row ->
        row["candidate_id"] == candidate_id
      end)
      |> Enum.group_by(fn row -> {row["class"], row["item"]} end)
      |> Map.new(fn {key, rows} ->
        {key, rows |> Enum.max_by(fn r -> {r["seq"] || 0, r["checked_at"] || ""} end)}
      end)

    items =
      Enum.flat_map(classes, fn class ->
        Enum.map(template[class] || [], fn item_name ->
          case Map.get(recorded, {class, item_name}) do
            nil ->
              %{"class" => class, "item" => item_name, "result" => "not_checked"}

            row ->
              %{
                "class" => class,
                "item" => item_name,
                "result" => row["result"],
                "evidence_ref" => row["evidence_ref"]
              }
          end
        end)
      end)

    case Native.call(&Native.Compliance.evaluate_checklist/1, %{"items" => items}) do
      {:ok, %{"verdict" => verdict, "failing" => failing, "missing" => missing}} ->
        {verdict, failing, missing}

      {:error, _} ->
        {"incomplete", [], ["checklist evaluation failed"]}
    end
  end
end
