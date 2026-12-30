defmodule CosmoHost.DeskCore do
  @moduledoc """
  The desk core behind the Wave 1 restored tools (Cosmo tool
  re-port, Wave 1 — ELIXIR desk core): the host-state orchestration
  the shelved Python build's `lead.py` / `systems.py` / `quality.py`
  families performed, rebuilt host-native over this host's own
  state. The behaviour contract is the Python build's documented
  catalogue (git tag `python-build-final-2026-12-23`,
  `docs/tool-catalog.md`); where the Python tool ran behind an
  injected seam that defaulted to unconfigured, the host-native
  seam is named in the tool's own result instead of being faked:

    * intake, graphs, contract acks/proposals and the cache are
      JSON stores under the desk root (see `root/0`), mutated one
      transaction at a time under a `:global` lock — the Python
      stores' reload-mutate-atomic-replace discipline;
    * lead events are an append-only NDJSON store under the desk
      root; `sys_events_query` reads that same store;
    * the agent bus is the desk's own job registry (the Python bus
      was an injected seam; no live bus backend is configured in
      this host, and a started job says so in its record);
    * `sys_index_query` runs read-only SQL against the continuum
      ledger this host already owns (`CosmoHost.Continuum.Ledger`);
    * `qua_receipt_approve` stamps a receipt file and, when the
      ledger is enabled, seeds the ledger receipt that the kept
      `lead_receipt_check` validates — the kept read closing the
      loop on the restored write.

  Approval semantics are the caller's gate (KeptTools refuses
  approval-required tools before dispatch); this module performs
  the work. Every function takes the tool's args map and returns
  `{:ok, result_map}` or `{:error, reason}` in the kept-tool shape:
  structured errors, never silent drops, bounded outputs.
  """

  alias CosmoHost.Agent.Redact
  alias CosmoHost.Connections.Exec
  alias CosmoHost.Continuum
  alias CosmoHost.Continuum.Ledger
  alias CosmoHost.KeptTools
  alias CosmoHost.VendorApi

  @bot_id "omega-host"
  @ack_statuses ["accepted", "rejected", "in_progress", "done"]
  @graph_actions ["claim", "release", "complete"]
  @event_payload_limit 4_096
  @artifact_limit 60_000
  @snippet_limit 1_500
  @intake_lease_seconds 3_600

  @doc "This host's desk identity (the Python build's bot id, host form)."
  def bot_id, do: @bot_id

  @doc """
  The desk root: `:desk_root` config when set (tests), else
  `desk_state/` under the host's app root.
  """
  def root do
    Application.get_env(:cosmo_host, :desk_root) ||
      Path.join(app_root(), "desk_state")
  end

  defp app_root, do: Application.get_env(:cosmo_host, :app_root) || File.cwd!()
  defp repo_root, do: Path.dirname(app_root())

  defp now_iso, do: Continuum.iso_now()
  defp now_seconds, do: System.os_time(:second)
  defp unique_hex(bytes), do: Base.encode16(:crypto.strong_rand_bytes(bytes), case: :lower)

  # ------------------------------------------------------------------
  # Store plumbing: one JSON document per store, reload-mutate-
  # atomic-replace under a global lock (the Python stores' shape).

  defp store_path(name), do: Path.join(root(), name)

  defp read_store(name, default) do
    case File.read(store_path(name)) do
      {:ok, text} ->
        case Jason.decode(text) do
          {:ok, decoded} when is_map(decoded) ->
            decoded

          _ ->
            raise ArgumentError, "desk store #{name} is corrupt (not a JSON object)"
        end

      {:error, :enoent} ->
        default

      {:error, reason} ->
        raise ArgumentError, "desk store #{name} cannot be read: #{inspect(reason)}"
    end
  end

  defp write_store(name, data) do
    path = store_path(name)
    File.mkdir_p!(Path.dirname(path))
    tmp = path <> ".tmp-" <> unique_hex(4)
    File.write!(tmp, Jason.encode!(data) <> "\n")
    File.rename!(tmp, path)
    :ok
  end

  # Run `fun` against the store's current document; `fun` returns
  # {reply, new_document} to persist, or {reply, :unchanged}.
  defp transact(name, default, fun) do
    :global.trans(
      {__MODULE__, self()},
      fn ->
        data = read_store(name, default)

        case fun.(data) do
          {reply, :unchanged} ->
            reply

          {reply, new_data} ->
            write_store(name, new_data)
            reply
        end
      end,
      [node()]
    )
  end

  # ------------------------------------------------------------------
  # Argument helpers (the Python tools' ValueError contract, in the
  # kept tools' {:error, binary} shape)

  defp req_string(args, name) do
    case args[name] do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, "#{name} must be a non-empty string"}
    end
  end

  defp opt_string(args, name) do
    case args[name] do
      nil -> {:ok, nil}
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, "#{name} must be a non-empty string"}
    end
  end

  defp opt_limit(args, default, max) do
    case args["limit"] do
      nil -> {:ok, default}
      value when is_integer(value) and value >= 1 -> {:ok, min(value, max)}
      _ -> {:error, "limit must be a positive integer"}
    end
  end

  defp repo_relative?(path) when is_binary(path) and path != "" do
    Path.type(path) != :absolute and ".." not in Path.split(path)
  end

  defp repo_relative?(_), do: false

  defp secret_shaped?(text) when is_binary(text), do: KeptTools.scan_content(text) != []

  defp no_secret(field, text) do
    if is_binary(text) and secret_shaped?(text) do
      {:error, "secret_refused: #{field} may not contain credential shapes"}
    else
      :ok
    end
  end

  # ------------------------------------------------------------------
  # lead_docs_search — search the docs index (read-only)

  @doc """
  Search the desk's document roots (the configured docs root, else
  the repo's `docs/`, plus the host's carried skills) for a literal
  query. A chunk is not a repo fact until the file is opened — the
  Python tool's note, kept. Bounded: at most `limit` results
  (default 8, max 50), each snippet bounded.
  """
  def docs_search(args) do
    with {:ok, query} <- req_string(args, "query"),
         {:ok, limit} <- opt_limit(args, 8, 50) do
      roots = docs_roots()

      if roots == [] do
        {:ok,
         %{
           "tool" => "lead_docs_search",
           "results" => [],
           "error" =>
             "not_configured: no docs root exists in this host (no configured docs root, no repo docs/, no carried skills)"
         }}
      else
        needle = String.downcase(query)

        results =
          roots
          |> Enum.flat_map(&search_root(&1, needle))
          |> Enum.sort_by(fn r -> {-r["score"], r["document"]} end)
          |> Enum.take(limit)

        {:ok,
         %{
           "tool" => "lead_docs_search",
           "results" => results,
           "note" => "a chunk is not a repository fact until the file is opened"
         }}
      end
    end
  end

  defp docs_roots do
    configured = Application.get_env(:cosmo_host, :desk_docs_root)

    candidates = [
      configured,
      Path.join(repo_root(), "docs"),
      Path.join(app_root(), "priv/skills")
    ]

    candidates |> Enum.filter(&is_binary/1) |> Enum.uniq() |> Enum.filter(&File.dir?/1)
  end

  defp search_root(root, needle) do
    root
    |> Path.join("**/*.{md,txt,json}")
    |> Path.wildcard()
    |> Enum.filter(&File.regular?/1)
    |> Enum.flat_map(fn file ->
      case File.read(file) do
        {:ok, content} ->
          case count_occurrences(String.downcase(content), needle) do
            0 ->
              []

            score ->
              [
                %{
                  "content" => snippet(content, needle),
                  "document" => Path.relative_to(file, repo_root()),
                  "dataset_id" => nil,
                  "score" => score
                }
              ]
          end

        _ ->
          []
      end
    end)
  end

  defp count_occurrences(haystack, needle) do
    haystack |> :binary.matches(needle) |> length()
  end

  # Grapheme-safe snippet: the first line containing the needle,
  # with one neighbour each side, cut with String.slice/2 (which
  # never splits a UTF-8 codepoint) — byte offsets computed on the
  # downcased text would not be valid offsets into the original.
  defp snippet(content, needle) do
    lines = String.split(content, "\n")
    index = Enum.find_index(lines, &String.contains?(String.downcase(&1), needle))

    lines
    |> Enum.slice(max((index || 0) - 1, 0), 3)
    |> Enum.join("\n")
    |> String.slice(0, @snippet_limit)
  end

  # ------------------------------------------------------------------
  # lead_ownership_resolve — path owners from ownership.yaml (read-only)

  @doc """
  Resolve each path's owner from `ownership.yaml` (last match
  wins, as the Python resolver). The manifest is read from the
  configured `:desk_ownership_path`, else the repo root, else the
  app root; absent, the tool reports `not_configured` — it never
  invents an owner.
  """
  def ownership_resolve(args) do
    paths = args["paths"]

    if is_list(paths) and paths != [] and Enum.all?(paths, &is_binary/1) do
      case ownership_manifest() do
        {:ok, text} ->
          rules = load_ownership(text)

          results =
            Enum.map(paths, fn path ->
              owner = resolve_owner(path, rules)

              %{
                "path" => path,
                "owner" => owner,
                "mine" => owner == @bot_id,
                "unowned" => is_nil(owner)
              }
            end)

          {:ok, %{"tool" => "lead_ownership_resolve", "results" => results}}

        :missing ->
          {:error, "not_configured: ownership.yaml is not in this root"}
      end
    else
      {:error, "paths must be a non-empty list of strings"}
    end
  end

  defp ownership_manifest do
    candidates =
      [Application.get_env(:cosmo_host, :desk_ownership_path)] ++
        [Path.join(repo_root(), "ownership.yaml"), Path.join(app_root(), "ownership.yaml")]

    Enum.find_value(candidates, :missing, fn
      nil ->
        nil

      path ->
        case File.read(path) do
          {:ok, text} -> {:ok, text}
          _ -> nil
        end
    end)
  end

  # Parse `pattern:`/`owner:` pairs (the Python loader's shape).
  defp load_ownership(text) do
    {rules, _pending} =
      Enum.reduce(String.split(text, "\n"), {[], nil}, fn line, {rules, pattern} ->
        stripped =
          line |> String.trim() |> String.trim_leading("- ") |> String.trim()

        cond do
          String.starts_with?(stripped, "pattern:") ->
            value =
              stripped
              |> String.split(":", parts: 2)
              |> List.last()
              |> String.trim()
              |> strip_quotes()

            {rules, value}

          String.starts_with?(stripped, "owner:") and not is_nil(pattern) ->
            value =
              stripped
              |> String.split(":", parts: 2)
              |> List.last()
              |> String.trim()
              |> strip_quotes()

            {rules ++ [{pattern, value}], nil}

          true ->
            {rules, pattern}
        end
      end)

    rules
  end

  defp strip_quotes(value),
    do:
      value
      |> String.trim_leading("\"")
      |> String.trim_trailing("\"")
      |> String.trim_leading("'")
      |> String.trim_trailing("'")

  defp resolve_owner(path, rules) do
    Enum.reduce(rules, nil, fn {pattern, owner}, acc ->
      if glob_match?(pattern, path), do: owner, else: acc
    end)
  end

  # Segment-wise glob: `**` spans segments, `*`/`?` stay inside one
  # segment; a whole-string fnmatch fallback mirrors the Python
  # resolver's second chance.
  defp glob_match?(pattern, path) do
    segments_match?(String.split(pattern, "/"), String.split(path, "/")) or
      fnmatch?(pattern, path)
  end

  defp segments_match?([], []), do: true

  defp segments_match?(["**" | rest], segments) do
    segments_match?(rest, segments) or
      (segments != [] and segments_match?(["**" | rest], tl(segments)))
  end

  defp segments_match?([p | prest], [s | srest]),
    do: segment_match?(p, s) and segments_match?(prest, srest)

  defp segments_match?(_, _), do: false

  defp segment_match?(pattern, segment) do
    source =
      pattern
      |> String.graphemes()
      |> Enum.map(fn
        "*" -> ".*"
        "?" -> "."
        char -> Regex.escape(char)
      end)
      |> Enum.join()

    Regex.match?(Regex.compile!("\\A" <> source <> "\\z"), segment)
  end

  defp fnmatch?(pattern, path) do
    source =
      pattern
      |> String.graphemes()
      |> Enum.map(fn
        "*" -> ".*"
        "?" -> "."
        char -> Regex.escape(char)
      end)
      |> Enum.join()

    Regex.match?(Regex.compile!("\\A" <> source <> "\\z"), path)
  end

  # ------------------------------------------------------------------
  # lead_event_emit + the event store sys_events_query reads

  @doc """
  Append one lead event to the desk's append-only NDJSON event
  store (payload bounded at 4 KB, secret-shaped payloads refused —
  the Python store redacted values; this host refuses instead of
  storing a credential shape). Forwarding is not configured in
  this host, and the result says so (`emitted: false`).
  """
  def event_emit(args) do
    with {:ok, kind} <- req_string(args, "kind"),
         {:ok, graph_id} <- opt_string(args, "graph_id"),
         {:ok, task_id} <- opt_string(args, "task_id") do
      payload = args["payload"] || %{}

      cond do
        not is_map(payload) ->
          {:error, "payload must be an object"}

        byte_size(Jason.encode!(payload)) > @event_payload_limit ->
          {:error, "payload_too_large: payload exceeds 4 KB"}

        secret_shaped?(Jason.encode!(payload)) ->
          {:error, "secret_refused: event payloads may not contain credential shapes"}

        true ->
          record =
            append_event(%{
              "kind" => kind,
              "graph_id" => graph_id,
              "task_id" => task_id,
              "payload" => payload,
              "actor" => "agent"
            })

          {:ok,
           %{"tool" => "lead_event_emit", "ok" => true, "stored" => record, "emitted" => false}}
      end
    end
  rescue
    e in ArgumentError -> {:error, Exception.message(e)}
  end

  defp events_path, do: store_path("events.ndjson")

  defp append_event(event) do
    :global.trans(
      {__MODULE__, self()},
      fn ->
        File.mkdir_p!(root())
        seq = next_event_seq()
        record = Map.merge(%{"seq" => seq, "ts" => now_iso()}, event)
        File.write!(events_path(), Jason.encode!(record) <> "\n", [:append])
        record
      end,
      [node()]
    )
  end

  defp next_event_seq do
    rows = read_events()
    seqs = rows |> Enum.map(& &1["seq"]) |> Enum.filter(&is_integer/1)

    case seqs do
      [] -> length(rows) + 1
      _ -> Enum.max(seqs) + 1
    end
  end

  @doc "Every event record in file order (torn final line skipped, as the Python store)."
  def read_events do
    case File.read(events_path()) do
      {:ok, text} ->
        lines = text |> String.split("\n") |> Enum.filter(&(String.trim(&1) != ""))

        lines
        |> Enum.with_index(1)
        |> Enum.flat_map(fn {line, index} ->
          case Jason.decode(line) do
            {:ok, row} when is_map(row) ->
              [row]

            _ ->
              if index == length(lines) do
                # a torn final record (crash mid-append) is skipped
                []
              else
                raise ArgumentError, "event store corrupt at line #{index}"
              end
          end
        end)

      _ ->
        []
    end
  end

  @doc """
  Query the desk event ledger with structured filters
  (`limit`/`surface`/`kind`/`session_id`; `since` is accepted and
  ignored, exactly as the Python tool's structured backend
  contract stated). Read-only.
  """
  def events_query(args) do
    with {:ok, limit} <- opt_limit(args, 100, 500),
         :ok <- check_filter(args, "surface"),
         :ok <- check_filter(args, "kind"),
         :ok <- check_filter(args, "session_id") do
      rows =
        read_events()
        |> Enum.filter(&event_matches?(&1, args))
        |> Enum.take(-limit)

      {:ok, %{"tool" => "sys_events_query", "rows" => rows, "count" => length(rows)}}
    end
  rescue
    e in ArgumentError -> {:error, Exception.message(e)}
  end

  defp check_filter(args, name) do
    case args[name] do
      nil -> :ok
      value when is_binary(value) and value != "" -> :ok
      _ -> {:error, "#{name} must be a non-empty string"}
    end
  end

  defp event_matches?(row, args) do
    payload = if is_map(row["payload"]), do: row["payload"], else: %{}

    matches?(args["kind"], row["kind"]) and
      matches?(args["surface"], payload["surface"] || row["surface"]) and
      matches?(args["session_id"], payload["session_id"] || row["task_id"])
  end

  defp matches?(nil, _value), do: true
  defp matches?(filter, value), do: filter == value

  # ------------------------------------------------------------------
  # lead_render_prompt — assemble the seat prompt (read-only)

  @doc """
  Assemble the seat prompt from this host's own soul text plus its
  served roster and carried skills, returning the text and its
  sha256 (the Python tool's return shape). A prompt still carrying
  `{{` placeholders is refused, as the Python assembler check did.
  """
  def render_prompt(tools) do
    skills =
      case CosmoHost.Skills.list() do
        {:ok, entries} -> Enum.map(entries, & &1["id"])
        _ -> []
      end

    text =
      CosmoHost.Soul.text() <>
        "\n\n<!-- desk core: served tools -->\n" <>
        Enum.map_join(tools, "\n", &("- " <> &1)) <>
        "\n\n<!-- desk core: carried skills -->\n" <>
        Enum.map_join(skills, "\n", &("- " <> &1)) <> "\n"

    if String.contains?(text, "{{") do
      {:error, "upstream_error: assembled prompt still has placeholders"}
    else
      {:ok,
       %{
         "tool" => "lead_render_prompt",
         "prompt" => text,
         "sha256" => CosmoHost.Skills.sha256(text)
       }}
    end
  end

  # ------------------------------------------------------------------
  # Intake: the JSON work-order queue (claims are exclusive)

  @intake_default %{"orders" => []}

  @doc """
  Append one open work order and return it. Host-internal (the
  desk's own submission seam — no roster tool submits, exactly as
  in the Python build, where submission was the gateway's). An order
  that already carries one of the links is returned instead.
  """
  def submit_intake(ask, origin \\ "local", links \\ []) do
    record = %{
      "intake_id" => "in-" <> unique_hex(6),
      "origin" => origin,
      "ask" => ask,
      "status" => "open",
      "links" => links,
      "graph_id" => nil,
      "message" => nil,
      "by" => nil,
      "claimed_at" => nil
    }

    transact("intake.json", @intake_default, fn data ->
      orders = data["orders"] || []

      case Enum.find(orders, fn order -> Enum.any?(links, &(&1 in (order["links"] || []))) end) do
        nil -> {{:ok, record}, %{"orders" => orders ++ [record]}}
        existing -> {{:ok, existing}, :unchanged}
      end
    end)
  end

  @doc "Orders per status, from the current store."
  def intake_counts do
    data = read_store("intake.json", @intake_default)
    Enum.frequencies_by(data["orders"] || [], &(&1["status"] || "open"))
  end

  @doc """
  Claim the oldest open work order (optionally for one origin).
  Orders claimed longer than the lease (1 h) are released first,
  so a crashed dispatcher never strands the queue — the Python
  store's reclamation, kept. Empty queue: `work_order: nil` plus
  the counts, never an error.
  """
  def intake_next(args) do
    with {:ok, origin} <- opt_string(args, "origin") do
      transact("intake.json", @intake_default, fn data ->
        now = now_seconds()
        orders = reclaim_stale(data["orders"] || [], now)

        {claimed, orders} =
          Enum.reduce(orders, {nil, []}, fn order, {found, acc} ->
            if is_nil(found) and order["status"] == "open" and
                 (is_nil(origin) or order["origin"] == origin) do
              claimed = %{
                order
                | "status" => "in_progress",
                  "by" => @bot_id,
                  "claimed_at" => now
              }

              {claimed, acc ++ [claimed]}
            else
              {found, acc ++ [order]}
            end
          end)

        counts = Enum.frequencies_by(orders, &(&1["status"] || "open"))

        result =
          if claimed do
            %{
              "tool" => "lead_intake_next",
              "work_order" => claimed,
              "queue" => counts,
              "next" => "Stage 1: ORIGINAL is work_order.ask verbatim"
            }
          else
            %{"tool" => "lead_intake_next", "work_order" => nil, "queue" => counts}
          end

        {{:ok, result}, %{"orders" => orders}}
      end)
    end
  end

  defp reclaim_stale(orders, now) do
    Enum.map(orders, fn order ->
      claimed_at = order["claimed_at"]

      if order["status"] == "in_progress" and is_number(claimed_at) and
           now - claimed_at > @intake_lease_seconds do
        %{order | "status" => "open", "by" => nil, "claimed_at" => nil}
      else
        order
      end
    end)
  end

  @doc """
  Ack one order: merge the ack (status one of accepted / rejected
  / in_progress / done, plus graph_id / message / links when
  given). A GitHub-linked GitHub-origin order is told on its issue
  by a comment, through the GitHub tracker's token; without one it
  reports `delivered: false, reason: notifier is not configured`.
  Any other order reports `origin has no callback`. Never a silent
  drop.
  """
  def intake_ack(args) do
    with {:ok, intake_id} <- req_string(args, "intake_id"),
         {:ok, status} <- req_string(args, "status") do
      if status not in @ack_statuses do
        {:error, "status must be one of #{Enum.join(@ack_statuses, ", ")}"}
      else
        transact("intake.json", @intake_default, fn data ->
          orders = data["orders"] || []

          case Enum.find(orders, &(&1["intake_id"] == intake_id)) do
            nil ->
              {{:error, "not_found: no intake #{intake_id}"}, :unchanged}

            order ->
              ack = %{"status" => status, "by" => @bot_id}
              ack = if args["graph_id"], do: Map.put(ack, "graph_id", args["graph_id"]), else: ack
              ack = if args["message"], do: Map.put(ack, "message", args["message"]), else: ack
              ack = if is_list(args["links"]), do: Map.put(ack, "links", args["links"]), else: ack
              updated = Map.merge(order, ack)

              orders =
                Enum.map(orders, fn o -> if o["intake_id"] == intake_id, do: updated, else: o end)

              {{:ok, updated}, %{"orders" => orders}}
          end
        end)
        |> notified()
      end
    end
  end

  # The comment is posted after the store's lock is given up.
  defp notified({:ok, order}) do
    {:ok,
     %{"tool" => "lead_intake_ack", "ok" => true, "intake" => order, "notify" => notify(order)}}
  end

  defp notified({:error, _} = error), do: error

  defp notify(order) do
    issue =
      Enum.find_value(order["links"] || [], fn link ->
        is_binary(link) &&
          Regex.run(
            ~r{\Ahttps://github\.com/([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)/issues/(\d+)\z},
            link
          )
      end)

    case {order["origin"], issue} do
      {"github", [url, repo, number]} -> comment_on(order, url, repo, number)
      _ -> %{"delivered" => false, "reason" => "origin has no callback"}
    end
  end

  defp comment_on(order, url, repo, number) do
    case Application.get_env(:cosmo_host, :tracker, [])[:github] do
      nil ->
        %{"delivered" => false, "reason" => "notifier is not configured", "target" => url}

      config ->
        # The marker keeps the webhook from reading it back.
        message = if order["message"], do: "\n\n" <> Redact.scrub(order["message"]), else: ""

        body =
          "<!-- cosmo:intake:#{order["intake_id"]} -->\n\n" <>
            "Work order #{order["intake_id"]}: #{order["status"]}" <> message

        api = Keyword.get(config, :api_url, "https://api.github.com")
        thread = "#{api}/repos/#{repo}/issues/#{number}/comments"

        case VendorApi.request("GitHub", :post, thread, config[:token], %{body: body}) do
          {:ok, _} -> %{"delivered" => true, "target" => url}
          {:error, reason} -> %{"delivered" => false, "reason" => reason, "target" => url}
        end
    end
  end

  # ------------------------------------------------------------------
  # Planning graphs: register + claim/release/complete over nodes

  @graphs_default %{"graphs" => %{}}

  @doc """
  Register one planning graph (idempotent: re-registering returns
  the existing graph, marked). Nodes start `open`.
  """
  def graph_register(args) do
    with {:ok, graph_id} <- req_string(args, "graph_id"),
         {:ok, repo} <- req_string(args, "repo") do
      nodes = args["nodes"] || []

      if is_list(nodes) and Enum.all?(nodes, &(is_map(&1) and is_binary(&1["node_id"]))) do
        transact("graphs.json", @graphs_default, fn data ->
          graphs = data["graphs"] || %{}

          case Map.fetch(graphs, graph_id) do
            {:ok, existing} ->
              {{:ok,
                %{
                  "tool" => "lead_graph_register",
                  "ok" => true,
                  "graph_id" => graph_id,
                  "already_registered" => true,
                  "graph" => existing
                }}, :unchanged}

            :error ->
              graph = %{
                "graph_id" => graph_id,
                "repo" => repo,
                "status" => "planning",
                "registered_at" => now_iso(),
                "nodes" =>
                  Map.new(nodes, fn n ->
                    {n["node_id"],
                     %{
                       "node_id" => n["node_id"],
                       "state" => "open",
                       "lease_id" => nil,
                       "by" => nil
                     }}
                  end)
              }

              {{:ok,
                %{
                  "tool" => "lead_graph_register",
                  "ok" => true,
                  "graph_id" => graph_id,
                  "graph" => graph
                }}, %{"graphs" => Map.put(graphs, graph_id, graph)}}
          end
        end)
      else
        {:error, "nodes must be a list of objects with a node_id"}
      end
    end
  end

  @doc """
  Claim, release, or complete one graph node. Legal transitions:
  `open --claim--> claimed --release--> open`,
  `claimed --complete--> completed`. Release/complete require the
  lease the claim issued. Anything else is refused as an illegal
  transition with the node's current state named — never applied.
  """
  def graph_state(args) do
    with {:ok, graph_id} <- req_string(args, "graph_id"),
         {:ok, node_id} <- req_string(args, "node_id"),
         {:ok, action} <- req_string(args, "action") do
      if action not in @graph_actions do
        {:error, "action must be claim, release, or complete"}
      else
        transact("graphs.json", @graphs_default, fn data ->
          graphs = data["graphs"] || %{}
          graph = graphs[graph_id]
          node = graph && graph["nodes"][node_id]

          cond do
            is_nil(graph) ->
              {{:error, "not_found: no graph #{graph_id}"}, :unchanged}

            is_nil(node) ->
              {{:error, "not_found: no node #{node_id} in graph #{graph_id}"}, :unchanged}

            true ->
              case transition(node, action, args) do
                {:ok, updated, extra} ->
                  graph = put_in(graph, ["nodes", node_id], updated)

                  result =
                    Map.merge(
                      %{
                        "tool" => "lead_graph_state",
                        "ok" => true,
                        "action" => action,
                        "graph_id" => graph_id,
                        "node_id" => node_id,
                        "state" => updated["state"]
                      },
                      extra
                    )

                  {{:ok, result}, %{"graphs" => Map.put(graphs, graph_id, graph)}}

                {:error, _} = error ->
                  {error, :unchanged}
              end
          end
        end)
      end
    end
  end

  defp transition(node, "claim", args) do
    if node["state"] == "open" do
      lease = "lease-" <> unique_hex(6)

      updated = %{
        node
        | "state" => "claimed",
          "lease_id" => lease,
          "by" => args["surface"] || "lead"
      }

      {:ok, updated, %{"lease_id" => lease}}
    else
      {:error, "illegal_transition: cannot claim a node in state #{node["state"]}"}
    end
  end

  defp transition(node, action, args) when action in ["release", "complete"] do
    lease = args["lease_id"]

    cond do
      not (is_binary(lease) and lease != "") ->
        {:error, "lease_id is required for #{action} actions"}

      node["state"] != "claimed" ->
        {:error, "illegal_transition: cannot #{action} a node in state #{node["state"]}"}

      lease != node["lease_id"] ->
        {:error, "lease_mismatch: the lease does not match this node's claim"}

      action == "release" ->
        {:ok, %{node | "state" => "open", "lease_id" => nil, "by" => nil}, %{}}

      true ->
        updated =
          node
          |> Map.put("state", "completed")
          |> Map.put("lease_id", nil)
          |> Map.put("result", %{
            "summary" => args["note"] || "completed via the desk core",
            "tests_pass" => false
          })

        {:ok, updated, %{}}
    end
  end

  # ------------------------------------------------------------------
  # The agent bus: the desk's own job registry

  @bus_default %{"jobs" => %{}}

  @doc """
  Start one agent-bus job in the desk's job registry. The Python
  bus was an injected seam (unconfigured in the shelved wiring);
  this host's seam is its own registry, and the job record says
  so (`backend: desk-registry`). Idempotent on
  `idempotency_key` when one is given.
  """
  def bus_start(args) do
    with {:ok, runtime} <- req_string(args, "runtime"),
         {:ok, goal} <- req_string(args, "goal"),
         :ok <- no_secret("goal", goal) do
      transact("bus.json", @bus_default, fn data ->
        jobs = data["jobs"] || %{}
        key = args["idempotency_key"]

        existing =
          if is_binary(key) and key != "" do
            Enum.find_value(jobs, fn {_id, job} ->
              if job["idempotency_key"] == key, do: job
            end)
          end

        if existing do
          {{:ok,
            %{"tool" => "lead_bus_start", "ok" => true, "job" => existing, "deduplicated" => true}},
           :unchanged}
        else
          job = %{
            "job_id" => "bus-" <> unique_hex(6),
            "runtime" => runtime,
            "goal" => goal,
            "provider" => args["provider"],
            "idempotency_key" => key,
            "status" => "running",
            "backend" => "desk-registry",
            "started_at" => now_iso(),
            "result" => nil
          }

          {{:ok, %{"tool" => "lead_bus_start", "ok" => true, "job" => job}},
           %{"jobs" => Map.put(jobs, job["job_id"], job)}}
        end
      end)
    end
  end

  @doc "Mark one bus job complete with a result. Host-internal (the runner's seam)."
  def bus_complete(job_id, result) do
    transact("bus.json", @bus_default, fn data ->
      jobs = data["jobs"] || %{}

      case Map.fetch(jobs, job_id) do
        {:ok, job} ->
          updated = %{job | "status" => "completed", "result" => result}
          {{:ok, updated}, %{"jobs" => Map.put(jobs, job_id, updated)}}

        :error ->
          {{:error, "not_found: no bus job #{job_id}"}, :unchanged}
      end
    end)
  end

  @doc """
  Wait for one bus job: poll the registry until the job leaves
  `running` or the timeout passes (default 30 s, capped at 30 —
  a desk read never hangs; the Python default of 180 s is bounded
  down to this host's deadline discipline and the cap is stated
  in the result).
  """
  def bus_wait(args) do
    with {:ok, job_id} <- req_string(args, "job_id") do
      timeout_sec =
        case args["timeout_sec"] do
          value when is_number(value) and value > 0 -> min(value, 30)
          _ -> 30
        end

      deadline = System.monotonic_time(:millisecond) + round(timeout_sec * 1000)
      wait_loop(job_id, deadline, timeout_sec)
    end
  end

  defp wait_loop(job_id, deadline, timeout_sec) do
    data = read_store("bus.json", @bus_default)
    job = (data["jobs"] || %{})[job_id]

    cond do
      is_nil(job) ->
        {:error, "not_found: no bus job #{job_id}"}

      job["status"] != "running" ->
        {:ok, %{"tool" => "lead_bus_wait", "ok" => true, "job" => job, "timed_out" => false}}

      System.monotonic_time(:millisecond) >= deadline ->
        {:ok,
         %{
           "tool" => "lead_bus_wait",
           "ok" => true,
           "job" => job,
           "timed_out" => true,
           "timeout_sec" => timeout_sec,
           "note" => "wait bounded at 30 s by the host's deadline discipline"
         }}

      true ->
        Process.sleep(100)
        wait_loop(job_id, deadline, timeout_sec)
    end
  end

  # ------------------------------------------------------------------
  # sys_index_query — read-only SQL over the host's own ledger

  @doc """
  Run one index SQL query against the continuum ledger (the
  host's own data plane — the Python tool's Timescale index store
  has no counterpart here, and the result names the backend).
  Read-only: only a single SELECT / WITH / VALUES / TABLE
  statement (optionally EXPLAIN-prefixed) is accepted; anything
  else is refused before the ledger is touched. Rows are bounded
  by `limit` (default 100, max 500). A disabled or unreachable
  ledger returns empty rows with the reason, as the Python tool
  returned empty rows with its not_configured error.
  """
  def index_query(args) do
    with {:ok, sql} <- req_string(args, "sql"),
         {:ok, limit} <- opt_limit(args, 100, 500),
         :ok <- check_read_sql(sql) do
      # Push the bound into the statement when it carries no LIMIT
      # of its own: trailing semicolons are stripped and the LIMIT
      # goes on a fresh line, so a trailing line comment cannot
      # comment it out. A statement with its own LIMIT keeps it;
      # the ledger binding's page cap still bounds what reaches
      # this process, and the rows are bounded again below.
      sql =
        if Regex.match?(~r/\blimit\b/i, sql) do
          sql
        else
          trimmed = sql |> String.trim() |> String.trim_trailing(";") |> String.trim()
          trimmed <> "\nLIMIT #{limit}"
        end

      if Ledger.enabled?() do
        case Ledger.query(sql) do
          {:ok, rows} ->
            bounded = Enum.take(rows, limit)

            {:ok,
             %{
               "tool" => "sys_index_query",
               "backend" => "continuum-ledger (Databend)",
               "rows" => bounded,
               "count" => length(bounded),
               "truncated" => length(rows) > limit
             }}

          {:error, reason} ->
            {:ok,
             %{
               "tool" => "sys_index_query",
               "rows" => [],
               "error" => "upstream_error: ledger query failed: #{inspect(reason)}"
             }}
        end
      else
        {:ok,
         %{
           "tool" => "sys_index_query",
           "rows" => [],
           "error" =>
             "not_configured: the continuum ledger is disabled in this environment, so no index store can be queried"
         }}
      end
    end
  end

  # The Python _check_sql contract: comments stripped, a single
  # statement, first keyword a read verb.
  defp check_read_sql(sql) do
    full = Regex.replace(~r{/\*.*?\*/}s, sql, " ")

    lines =
      full
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "--")))

    words =
      case lines do
        [] -> []
        [first | _] -> first |> String.replace("(", " (") |> String.split()
      end

    first = words |> List.first("") |> String.trim_trailing(";") |> String.downcase()

    first =
      if first == "explain" do
        words
        |> Enum.drop(1)
        |> Enum.map(&(&1 |> String.trim_trailing(";") |> String.downcase()))
        |> Enum.reject(&(&1 == "analyze"))
        |> List.first("")
      else
        first
      end

    joined = lines |> Enum.join(" ") |> String.trim() |> String.trim_trailing(";")

    write_verbs =
      ~w(insert update delete merge replace drop alter create truncate grant revoke copy)

    tokens =
      joined
      |> String.downcase()
      |> String.split(~r/[^a-z0-9_]+/, trim: true)
      |> MapSet.new()

    cond do
      lines == [] ->
        {:error, "sql must be a read-only SELECT/WITH query"}

      first not in ["select", "with", "values", "table"] ->
        {:error, "sql must be a read-only SELECT/WITH query"}

      String.contains?(joined, ";") ->
        {:error, "sql must be a single statement"}

      not MapSet.disjoint?(tokens, MapSet.new(write_verbs)) ->
        {:error, "sql must be a read-only SELECT/WITH query (write verb present)"}

      true ->
        :ok
    end
  end

  # ------------------------------------------------------------------
  # sys_cache — one namespaced cache entry (TTL store)

  @cache_default %{"entries" => %{}}

  @doc """
  Get, set, or delete one cache entry (namespaced `cosmo_host:`,
  TTL in seconds, `ttl_sec <= 0` expires immediately — the Python
  CacheStore semantics). A `set` value carrying a credential
  shape is refused, as the Python tool refused it.
  """
  def cache(args) do
    with {:ok, action} <- req_string(args, "action"),
         {:ok, key} <- req_string(args, "key"),
         :ok <- no_secret("key", key) do
      if action not in ["get", "set", "delete"] do
        {:error, "action must be get, set, or delete"}
      else
        namespaced = "cosmo_host:" <> key

        case action do
          "get" -> cache_get(key, namespaced)
          "delete" -> cache_delete(key, namespaced)
          "set" -> cache_set(args, key, namespaced)
        end
      end
    end
  end

  # The credential-shape scan runs over the value's JSON form, so
  # a credential shape nested in a map/list value is refused too,
  # not only a bare string value.
  defp value_text(value) when is_binary(value), do: value
  defp value_text(value), do: Jason.encode!(value)

  defp cache_get(key, namespaced) do
    transact("cache.json", @cache_default, fn data ->
      entries = data["entries"] || %{}
      entry = entries[namespaced]

      cond do
        is_nil(entry) ->
          {{:ok, %{"tool" => "sys_cache", "key" => key, "value" => nil}}, :unchanged}

        entry["expires_at"] <= now_seconds() ->
          {{:ok, %{"tool" => "sys_cache", "key" => key, "value" => nil}},
           %{"entries" => Map.delete(entries, namespaced)}}

        true ->
          {{:ok, %{"tool" => "sys_cache", "key" => key, "value" => entry["value"]}}, :unchanged}
      end
    end)
  end

  defp cache_delete(key, namespaced) do
    transact("cache.json", @cache_default, fn data ->
      entries = data["entries"] || %{}
      deleted = Map.has_key?(entries, namespaced)

      {{:ok, %{"tool" => "sys_cache", "key" => key, "deleted" => deleted}},
       %{"entries" => Map.delete(entries, namespaced)}}
    end)
  end

  defp cache_set(args, key, namespaced) do
    value = args["value"]
    ttl = args["ttl_sec"] || 3600

    cond do
      is_nil(value) ->
        {:error, "set needs a value"}

      not is_number(ttl) ->
        {:error, "ttl_sec must be a number of seconds"}

      secret_shaped?(value_text(value)) ->
        {:error, "secret_refused: cache values may not contain credentials"}

      true ->
        transact("cache.json", @cache_default, fn data ->
          entries = data["entries"] || %{}
          entry = %{"value" => value, "expires_at" => now_seconds() + ttl}

          {{:ok, %{"tool" => "sys_cache", "key" => key, "ok" => true}},
           %{"entries" => Map.put(entries, namespaced, entry)}}
        end)
    end
  end

  # ------------------------------------------------------------------
  # sys_contract_propose + the proposal record qua_* reads back

  @proposals_default %{"proposals" => %{}}

  @doc """
  Build a contract-change bundle for the operator (the host never
  pushes; the operator commits the bundle — the Python tool's
  posture, kept). The proposal is also recorded in the desk's
  proposal store, which is what `qua_contract_ack_status` reads
  its required consumers from when no contracts/changes file
  exists. Credential-shaped bodies are refused.
  """
  def contract_propose(args) do
    with {:ok, surface} <- req_string(args, "surface"),
         {:ok, body} <- req_string(args, "body"),
         {:ok, version} <- req_string(args, "version"),
         {:ok, summary} <- req_string(args, "summary"),
         {:ok, consumers} <- req_consumers(args) do
      cond do
        not repo_relative?(surface) ->
          {:error, "surface must be a repo-relative path"}

        secret_shaped?(body) ->
          {:error, "secret_refused: proposal body contains a credential shape"}

        not is_nil(args["change_id"]) and not plain_id?(args["change_id"]) ->
          {:error, "change_id must be a plain identifier"}

        not is_nil(args["migration_note"]) and not is_binary(args["migration_note"]) ->
          {:error, "invalid_args: migration_note must be a string"}

        secret_shaped?(summary) or
          (is_binary(args["migration_note"]) and secret_shaped?(args["migration_note"])) or
            Enum.any?(consumers, &secret_shaped?/1) ->
          {:error, "secret_refused: proposal text contains a credential shape"}

        not is_boolean(args["breaking"]) ->
          {:error, "breaking must be a boolean"}

        true ->
          change_id =
            case args["change_id"] do
              value when is_binary(value) -> value
              _ -> "ct-" <> unique_hex(3)
            end

          proposal = %{
            "change_id" => change_id,
            "proposed_by" => @bot_id,
            "surface" => surface,
            "breaking" => args["breaking"],
            "version" => version,
            "summary" => summary,
            "migration_note" => args["migration_note"],
            "consumers_required" => consumers,
            "acknowledgements" => []
          }

          record = emit_changes_yaml(proposal)
          branch = "#{@bot_id}/contract-#{change_id}"
          files = %{surface => body, "contracts/changes/#{change_id}.yaml" => record}

          result = %{
            "tool" => "sys_contract_propose",
            "ok" => true,
            "proposal" => proposal,
            "branch" => branch,
            "bundle" => %{
              "branch" => branch,
              "files" => files,
              "pr_title" =>
                "contract: #{change_id} (#{if args["breaking"], do: "breaking", else: "additive"})",
              "pr_body" =>
                "## Contract change `#{change_id}`\n\n#{summary}\n\n" <>
                  "- surface: `#{surface}`\n- version: #{version}\n- breaking: #{args["breaking"]}\n" <>
                  "- consumers required: #{Enum.join(consumers, ", ")}\n\n" <>
                  "Consumers acknowledge with `qua_contract_ack`."
            },
            "pushed" => false,
            "reason" => "the host never pushes; the operator commits this bundle"
          }

          transact("proposals.json", @proposals_default, fn data ->
            proposals = data["proposals"] || %{}
            {{:ok, result}, %{"proposals" => Map.put(proposals, change_id, proposal)}}
          end)
      end
    end
  end

  defp req_consumers(args) do
    case args["consumers_required"] do
      list when is_list(list) and list != [] ->
        if Enum.all?(list, &(is_binary(&1) and &1 != "")),
          do: {:ok, list},
          else: {:error, "consumers_required must be a non-empty list of strings"}

      _ ->
        {:error, "consumers_required must be a non-empty list of strings"}
    end
  end

  # The fixed contract-change shape as YAML (the Python emitter's
  # key order and quoting rule).
  defp emit_changes_yaml(proposal) do
    lines =
      Enum.map(["change_id", "proposed_by", "surface", "version", "summary"], fn key ->
        "#{key}: #{yaml_str(proposal[key])}"
      end) ++
        [
          "breaking: #{if proposal["breaking"], do: "true", else: "false"}",
          "migration_note: #{if proposal["migration_note"], do: yaml_str(proposal["migration_note"]), else: "null"}",
          "consumers_required:"
        ] ++
        Enum.map(proposal["consumers_required"], &"  - #{yaml_str(&1)}") ++
        ["acknowledgements: []"]

    Enum.join(lines, "\n") <> "\n"
  end

  defp yaml_str(value) do
    text = to_string(value)

    if text == "" or text != String.trim(text) or
         String.contains?(text, [":", "#", "\n", "\"", "'"]) do
      Jason.encode!(text)
    else
      text
    end
  end

  # ------------------------------------------------------------------
  # sys_design_artifact_get — read one file at a VCS ref (read-only)

  @doc """
  Read one file at a VCS ref (default `origin/main`) via
  `git show`, truncated at 60 KB with the truncation marked —
  the Python tool's shape and limit.
  """
  def design_artifact_get(args) do
    with {:ok, path} <- req_string(args, "path") do
      ref = args["ref"] || "origin/main"

      cond do
        not repo_relative?(path) ->
          {:error, "invalid_args: path must be repo-relative"}

        not valid_ref?(ref) ->
          {:error,
           "invalid_args: ref must be a plain VCS ref (letters, digits, '.', '_', '-', '/'; never option-shaped)"}

        true ->
          case Exec.cmd("git", ["show", "#{ref}:#{path}"], 30, cd: repo_root()) do
            {:ok, text} ->
              {:ok,
               %{
                 "tool" => "sys_design_artifact_get",
                 "path" => path,
                 "ref" => ref,
                 "content" => String.slice(text, 0, @artifact_limit),
                 "truncated" => String.length(text) > @artifact_limit
               }}

            {:error, _} ->
              {:error, "not_found: #{path} is not on #{ref}"}
          end
      end
    end
  end

  # A VCS ref the artifact reader will pass to git: a plain ref
  # shape only — no leading dash (option injection), no colon or
  # whitespace (rev:path splitting), no ".." (range/parent games).
  defp valid_ref?(ref) do
    is_binary(ref) and ref != "" and
      not String.starts_with?(ref, "-") and not String.contains?(ref, "..") and
      Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9._\/-]*\z/, ref)
  end

  # ------------------------------------------------------------------
  # qua_receipt_approve — validate, stamp, and write one receipt

  @doc """
  Validate, stamp, and write one receipt file (repo-relative
  under the repo root). Validation is the host's receipt shape —
  the receipt must name its authoring bot and carry a tool and an
  outcome, the same fields the kept `lead_receipt_check` requires
  of a ledger receipt. Self-approval is refused: the desk cannot
  approve its own receipt, and a named approver may not be the
  receipt's author or the desk. The stamp is `approved_by` /
  `approved_at` (plus `approval_note` when a note is given;
  credential-shaped notes are refused). Nothing is pushed.

  When the continuum ledger is enabled, the approval also seeds
  the ledger receipt `ledger://receipts/<receipt_id>` so the kept
  `lead_receipt_check` validates the stamped approval — the kept
  read closing the loop on this restored write. The result names
  the ref and whether the seed landed.
  """
  def receipt_approve(args) do
    with {:ok, receipt_path} <- req_string(args, "receipt_path") do
      cond do
        not repo_relative?(receipt_path) ->
          {:error, "invalid_args: receipt_path must be repo-relative"}

        true ->
          do_receipt_approve(args, receipt_path)
      end
    end
  end

  defp do_receipt_approve(args, receipt_path) do
    # Confinement is canonical, not lexical: both the repo root
    # and the target's existing prefix are resolved through
    # symlinks, and the canonical target must sit under the
    # canonical root — a symlinked segment cannot carry the read
    # or the write outside the repo.
    root = canonical_path(repo_root())
    target = canonical_path(Path.join(repo_root(), receipt_path))

    if not (target == root or String.starts_with?(target, root <> "/")) do
      {:error, "invalid_args: receipt_path escapes the repo root"}
    else
      do_receipt_approve_at(args, receipt_path, target)
    end
  end

  # Resolve an absolute path through the symlinks of its existing
  # prefix; non-existent trailing components are appended as-is.
  defp canonical_path(path) do
    parts = Path.split(Path.expand(path))
    canonical_walk(parts, [], 0)
  end

  defp canonical_walk([], acc, _depth), do: Path.join(Enum.reverse(acc))

  defp canonical_walk(parts, acc, depth) when depth > 40,
    do: Path.join(Enum.reverse(acc) ++ parts)

  defp canonical_walk([part | rest], acc, depth) do
    candidate = Path.join(Enum.reverse([part | acc]))

    case File.read_link(candidate) do
      {:ok, link} ->
        target =
          if Path.type(link) == :absolute,
            do: link,
            else: Path.expand(link, Path.dirname(candidate))

        canonical_walk(Path.split(target) ++ rest, [], depth + 1)

      _ ->
        canonical_walk(rest, [part | acc], depth)
    end
  end

  defp do_receipt_approve_at(args, receipt_path, target) do
    with {:ok, text} <- read_receipt_file(target, receipt_path),
         {:ok, receipt} <- decode_receipt(text),
         :ok <- validate_receipt_shape(receipt),
         {:ok, stamp} <- approver_stamp(args, receipt),
         :ok <- check_note(args) do
      receipt =
        receipt
        |> Map.put("approved_by", stamp)
        |> Map.put("approved_at", now_iso())

      receipt =
        if is_binary(args["note"]) and args["note"] != "",
          do: Map.put(receipt, "approval_note", args["note"]),
          else: receipt

      File.write!(target, Jason.encode!(receipt, pretty: true) <> "\n")
      {receipt_ref, ledger_state} = seed_approval_receipt(receipt, receipt_path)

      {:ok,
       %{
         "tool" => "qua_receipt_approve",
         "ok" => true,
         "receipt_path" => receipt_path,
         "approved_by" => stamp,
         "receipt_ref" => receipt_ref,
         "ledger" => ledger_state,
         "pushed" => false,
         "reason" => "the host never pushes; the operator commits this stamp"
       }}
    end
  end

  defp read_receipt_file(target, _receipt_path) do
    case File.read(target) do
      {:ok, text} -> {:ok, text}
      _ -> {:error, "not_found: receipt file is not under this root"}
    end
  end

  defp decode_receipt(text) do
    case Jason.decode(text) do
      {:ok, receipt} when is_map(receipt) -> {:ok, receipt}
      _ -> {:error, "invalid_receipt: receipt is not valid JSON"}
    end
  end

  defp validate_receipt_shape(receipt) do
    cond do
      not (is_binary(receipt["bot"]) and receipt["bot"] != "") ->
        {:error, "invalid_receipt: receipt names no authoring bot"}

      not (is_binary(receipt["tool"]) and receipt["tool"] != "") ->
        {:error, "invalid_receipt: receipt names no tool"}

      not (is_binary(receipt["outcome"]) and receipt["outcome"] != "") ->
        {:error, "invalid_receipt: receipt names no outcome"}

      true ->
        :ok
    end
  end

  defp approver_stamp(args, receipt) do
    approver = args["approver"]

    cond do
      not is_nil(approver) and not is_binary(approver) ->
        {:error, "invalid_args: approver must be a string"}

      is_binary(approver) and String.trim(approver) != "" ->
        identity = String.trim(approver)

        if identity == receipt["bot"] or identity == @bot_id do
          {:error, "self_approval: the desk cannot approve its own receipt"}
        else
          {:ok, identity}
        end

      receipt["bot"] == @bot_id ->
        {:error, "self_approval: the desk cannot approve its own receipt"}

      true ->
        {:ok, @bot_id}
    end
  end

  defp check_note(args) do
    if is_binary(args["note"]) and secret_shaped?(args["note"]) do
      {:error, "secret_refused: approval notes may not contain credential shapes"}
    else
      :ok
    end
  end

  defp seed_approval_receipt(receipt, receipt_path) do
    receipt_id =
      cond do
        Ledger.valid_receipt_id?(receipt["receipt_id"]) ->
          receipt["receipt_id"]

        true ->
          slug =
            receipt_path
            |> Path.basename()
            |> String.replace(~r/\.[A-Za-z0-9]+\z/, "")
            |> String.replace(~r/[^A-Za-z0-9._-]/, "-")

          digest =
            :crypto.hash(:sha256, receipt_path)
            |> Base.encode16(case: :lower)
            |> String.slice(0, 8)

          "approval-" <> slug <> "-" <> digest
      end

    ref = "ledger://receipts/" <> receipt_id

    if Ledger.enabled?() do
      detail =
        "approved_by=#{receipt["approved_by"]} receipt_path=#{receipt_path} tool=#{receipt["tool"]} outcome=#{receipt["outcome"]}"

      case Ledger.seed_receipt(receipt_id, "qua_receipt_approve", "approved", detail) do
        :ok -> {ref, "seeded"}
        {:error, reason} -> {ref, "seed_failed: #{inspect(reason)}"}
      end
    else
      {ref, "ledger_disabled"}
    end
  end

  # ------------------------------------------------------------------
  # qua_contract_ack / qua_contract_ack_status

  @acks_default %{"acks" => %{}}

  @doc """
  Record one consumer ack. A rejection must name the blocker
  (a note of at least 20 characters) — the Python rule, kept.
  """
  def contract_ack(args) do
    with {:ok, change_id} <- req_string(args, "change_id") do
      ack = args["ack"]
      note = args["note"] || ""

      cond do
        not is_boolean(ack) ->
          {:error, "ack must be a boolean"}

        not is_binary(note) ->
          {:error, "note must be a string"}

        ack == false and String.length(note) < 20 ->
          {:error,
           "invalid_args: a rejection must name the blocker (note of at least 20 characters)"}

        secret_shaped?(note) ->
          {:error, "secret_refused: ack notes may not contain credential shapes"}

        true ->
          consumer =
            case args["consumer"] do
              value when is_binary(value) and value != "" -> String.trim(value)
              _ -> @bot_id
            end

          transact("acks.json", @acks_default, fn data ->
            acks = data["acks"] || %{}
            entry = acks[change_id] || %{"acknowledgements" => []}
            record = %{"bot" => consumer, "ack" => ack, "note" => note}
            entry = %{"acknowledgements" => (entry["acknowledgements"] || []) ++ [record]}

            {{:ok,
              %{
                "tool" => "qua_contract_ack",
                "ok" => true,
                "change_id" => change_id,
                "acknowledgements" => entry["acknowledgements"]
              }}, %{"acks" => Map.put(acks, change_id, entry)}}
          end)
      end
    end
  end

  @doc """
  Ack coverage for one change: required consumers come from the
  desk's proposal store (what `sys_contract_propose` recorded),
  else from a `contracts/changes/<change_id>` file under the repo
  root (yaml or json), else none are known. Read-only.
  """
  def contract_ack_status(args) do
    with {:ok, change_id} <- req_string(args, "change_id") do
      acks = read_store("acks.json", @acks_default)["acks"] || %{}
      entry = acks[change_id] || %{"acknowledgements" => []}
      acknowledgements = entry["acknowledgements"] || []
      required = required_consumers(change_id)

      # Coverage is computed from each bot's LATEST record: a
      # consumer who first rejects and later acks has acked.
      latest_by_bot =
        Enum.reduce(acknowledgements, %{}, fn record, acc ->
          Map.put(acc, record["bot"], record)
        end)

      latest = Map.values(latest_by_bot)

      acked =
        latest |> Enum.filter(& &1["ack"]) |> Enum.map(& &1["bot"]) |> Enum.uniq() |> Enum.sort()

      rejected = Enum.reject(latest, & &1["ack"])
      missing = Enum.sort(required -- acked)

      {:ok,
       %{
         "tool" => "qua_contract_ack_status",
         "change_id" => change_id,
         "consumers_required" => required,
         "acknowledged" => acked,
         "missing" => missing,
         "rejected" => rejected,
         "complete" => required != [] and missing == [] and rejected == []
       }}
    end
  end

  # A change_id names a file under contracts/changes only when it
  # is a plain identifier; anything else (path segments, dots,
  # separators) resolves no file, so no caller-supplied change_id
  # can read outside that directory.
  defp plain_id?(value) do
    is_binary(value) and byte_size(value) >= 1 and byte_size(value) <= 128 and
      not String.contains?(value, "..") and
      Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]*\z/, value)
  end

  defp required_consumers(change_id) do
    proposals = read_store("proposals.json", @proposals_default)["proposals"] || %{}

    case proposals[change_id] do
      %{"consumers_required" => list} when is_list(list) ->
        list

      _ ->
        if not plain_id?(change_id), do: [], else: find_consumers_file(change_id)
    end
  end

  defp find_consumers_file(change_id) do
    Enum.find_value([".yaml", ".yml", ".json"], [], fn suffix ->
      path = Path.join([repo_root(), "contracts", "changes", change_id <> suffix])

      case File.read(path) do
        {:ok, text} ->
          if suffix == ".json" do
            case Jason.decode(text) do
              {:ok, %{"consumers_required" => list}} when is_list(list) -> list
              _ -> []
            end
          else
            yaml_consumers(text)
          end

        _ ->
          nil
      end
    end)
  end

  # The `consumers_required` block list from the fixed-shape
  # proposal YAML (the Python reader's shape).
  defp yaml_consumers(text) do
    {_in_block, consumers} =
      Enum.reduce(String.split(text, "\n"), {false, []}, fn line, {in_block, acc} ->
        stripped = String.trim(line)

        cond do
          not in_block and stripped == "consumers_required:" ->
            {true, acc}

          in_block and stripped == "" ->
            {true, acc}

          in_block and String.starts_with?(stripped, "- ") ->
            item = stripped |> String.trim_leading("- ") |> String.trim()

            item =
              if String.starts_with?(item, "\"") and String.ends_with?(item, "\"") and
                   String.length(item) >= 2 do
                case Jason.decode(item) do
                  {:ok, decoded} -> decoded
                  _ -> item
                end
              else
                item
              end

            {true, acc ++ [item]}

          in_block ->
            {false, acc}

          true ->
            {in_block, acc}
        end
      end)

    consumers
  end
end
