defmodule OmegaHost.Learning.Moments do
  @moduledoc """
  Teachable Moments (design §3): one surface telling another, in
  structured form, "this happened, this is the lesson, here is the
  proof" — with provenance, evidence, and a receipted delivery
  obligation on the receiver.

  The design's transport, as the surfaces actually exist (§3.2):

    * **Mint into Substrate** as a `teachable:<slug>` fact through
      governed `memory_write` — **stops at the boundary**
      (`Boundaries.substrate_write/0`): the host's Substrate
      connection admits one anonymous read and presents no token.
      The moment is therefore minted into the learning layer's
      own ledger table (`continuum_teachables`), carrying
      `substrate_ref: nil` and the boundary string, ready to be
      relayed the day the write is admitted.
    * **Lend** (targeted moments) via `skill_lend_grant` —
      **stops at the boundary** (`Boundaries.skill_lending/0`):
      lending is flag-off (Q3) and the tools are unserved.
    * **Announce** on JetStream `continuum.teachable.<surface>`
      (broadcast: `continuum.teachable.broadcast`) — **built**:
      the CONTINUUM_MACHINES stream captures `continuum.>`, and
      the payload is refs only, per the flow rule.
    * **Deliver** by governed pull — **built**: the delivery is
      ledgered *before* the body is released (the P-ES-5 shape),
      and a pull by a surface the moment does not target is
      refused and ledgered.
    * **ACP leg** — **built as designed: a marked file drop**
      (`transport: "acp-file-drop"`), never mistaken for the
      governed path. ACP is a frozen six-tool pipe with no push;
      the drop is a file in a workspace, not a message to an agent.
    * **Realm receive leg** — designed, not admitted (§3.4, Q2):
      `RealmPull` refuses with the boundary until the owner
      admits the four read-only tools.

  Receiving obligations (§3.3) are functions here, each writing
  its receipt: `verify_and_file/3` (verify + file),
  `record_application/3` and `record_decline/3` (act or decline).
  An application inside a scored receiver episode also writes the
  `downstream` outcome on the source episode — the credit edge
  (§1.3.1 class 3) by which a lesson that helped is known.
  """

  alias OmegaHost.Continuum
  alias OmegaHost.Continuum.{Flow, Ledger}
  alias OmegaHost.Learning
  alias OmegaHost.Learning.{Boundaries, ContentPolicy, Store}

  @task_classes ~w(code-change research review ops forge recall trading-read other)

  # ------------------------------------------------------------------
  # Validation (pure)

  @doc """
  Validate a mint request (pure). `{:ok, attrs}` with defaults
  applied, or `{:error, reasons}`. Live evidence resolution is a
  second, separate step at mint time (refs must resolve in the
  ledger, exactly as outcomes require, §1.3.2).
  """
  def validate(attrs) when is_map(attrs) do
    reasons =
      []
      |> check_slug(attrs["slug"])
      |> check_surface("source_surface", attrs["source_surface"])
      |> check_target(attrs["target"])
      |> check_lesson(attrs["lesson"])
      |> check_evidence(attrs["evidence_refs"])

    case reasons do
      [] ->
        {:ok,
         %{
           "slug" => attrs["slug"],
           "source_surface" => attrs["source_surface"],
           "source_episode_id" => attrs["source_episode_id"],
           "target" => attrs["target"],
           "lesson" => attrs["lesson"],
           "evidence_refs" => attrs["evidence_refs"],
           "provenance" => attrs["provenance"] || %{"writer" => attrs["source_surface"]},
           "trust" => attrs["trust"] || "standard",
           "reverify_after" => attrs["reverify_after"],
           "supersedes" => attrs["supersedes"]
         }}

      _ ->
        {:error, reasons}
    end
  end

  def validate(_other), do: {:error, ["moment attrs must be a map"]}

  defp check_slug(reasons, slug) when is_binary(slug) do
    if String.starts_with?(slug, "teachable:") and
         Regex.match?(~r/^teachable:[a-z0-9][a-z0-9-]{2,}$/, slug) do
      reasons
    else
      ["slug must be teachable:<lowercase-slug>" | reasons]
    end
  end

  defp check_slug(reasons, _slug), do: ["slug must be teachable:<lowercase-slug>" | reasons]

  defp check_surface(reasons, _field, value) when is_binary(value) and value != "", do: reasons
  defp check_surface(reasons, field, _value), do: ["#{field} is required" | reasons]

  defp check_target(reasons, %{"kind" => "broadcast"}), do: reasons

  defp check_target(reasons, %{"kind" => "surface", "surface" => surface})
       when is_binary(surface) and surface != "",
       do: reasons

  defp check_target(reasons, _target),
    do: ["target must be %{kind: broadcast} or %{kind: surface, surface: name}" | reasons]

  defp check_lesson(reasons, %{"applicability" => applicability} = lesson) do
    reasons =
      case ContentPolicy.check_body(lesson) do
        :ok -> reasons
        {:error, body_reasons} -> body_reasons ++ reasons
      end

    classes = applicability["task_classes"] || []

    if is_list(classes) and classes != [] and Enum.all?(classes, &(&1 in @task_classes)) do
      reasons
    else
      ["lesson.applicability.task_classes must be a non-empty subset of the closed task-class list" | reasons]
    end
  end

  defp check_lesson(reasons, _lesson),
    do: ["lesson with applicability is required" | reasons]

  defp check_evidence(reasons, refs) when is_list(refs) and refs != [] do
    if Enum.all?(refs, &is_binary/1), do: reasons, else: ["evidence_refs must be strings" | reasons]
  end

  defp check_evidence(reasons, _refs), do: ["evidence_refs must be a non-empty list" | reasons]

  @doc """
  The pull entitlement (pure): a broadcast moment may be pulled by
  any surface; a targeted moment only by its target surface or by
  its source (the source reads its own moment back). Everything
  else is a refusal, ledgered by the caller.
  """
  def entitled?(%{"target" => %{"kind" => "broadcast"}}, puller)
      when is_binary(puller) and puller != "",
      do: true

  def entitled?(%{"target" => %{"kind" => "broadcast"}}, _puller), do: false

  def entitled?(%{"target" => %{"kind" => "surface", "surface" => target}, "source_surface" => source}, puller) do
    puller == target or puller == source
  end

  def entitled?(_moment, _puller), do: false

  @doc "The announce subject for a moment's target (broadcast or one surface)."
  def subject(%{"target" => %{"kind" => "surface", "surface" => surface}}),
    do: "continuum.teachable." <> sanitize(surface)

  def subject(_moment), do: "continuum.teachable.broadcast"

  defp sanitize(name), do: String.replace(name, ~r/[^A-Za-z0-9_-]/, "-")

  # ------------------------------------------------------------------
  # Mint + announce (§3.2 legs 1–2, host-side)

  @doc """
  Mint a moment: validate, resolve every evidence ref (an
  unresolvable ref refuses the mint, with the ref named — the
  §1.3.2 discipline), write the `continuum_teachables` row and
  the minted receipt, then announce on the flow (refs only). The
  returned moment carries its `announced` state and the boundary
  strings for the legs that stop (Substrate write, lending).
  """
  def mint(attrs) do
    if Ledger.enabled?() do
      with {:ok, valid} <- validate(attrs),
           :ok <- resolve_all(valid["evidence_refs"]) do
        moment_id = new_id("tm")
        now = Continuum.iso_now()

        moment =
          Map.merge(valid, %{
            "moment_id" => moment_id,
            "minted_at" => now,
            "memory_id" => nil,
            "substrate_ref" => nil,
            "forwarding" => %{
              "substrate_write" => Boundaries.substrate_write(),
              "skill_lending" => Boundaries.skill_lending()
            }
          })

        with :ok <- Store.ensure_tables(),
             :ok <- Store.insert_teachable(moment),
             :ok <-
               Ledger.seed_receipt(
                 moment_id,
                 "learning.teachable.minted",
                 "minted",
                 Jason.encode!(%{
                   "moment_id" => moment_id,
                   "slug" => moment["slug"],
                   "target" => moment["target"],
                   "substrate_ref" => nil
                 }),
                 moment["source_episode_id"] || moment_id
               ) do
          {:ok, announce(moment)}
        end
      end
    else
      {:error, :ledger_disabled}
    end
  end

  defp resolve_all(refs) do
    broken = Enum.reject(refs, &(Ledger.resolve_evidence(&1) != :unresolvable))

    case broken do
      [] -> :ok
      _ -> {:error, {:unresolvable_evidence, broken}}
    end
  end

  @doc """
  Announce a minted moment on its flow subject — refs only
  (`moment_id`, `slug`, source surface, the ledger ref), never
  the lesson body (the flow rule). A failed announce is ledgered
  and carried on the moment; the mint itself stands (the announce
  makes the pull timely; it is not the delivery).
  """
  def announce(moment) do
    payload = %{
      "moment_id" => moment["moment_id"],
      "slug" => moment["slug"],
      "source_surface" => moment["source_surface"],
      "memory_id" => nil,
      "host_ref" => "ledger://teachables/" <> moment["moment_id"]
    }

    case Flow.publish_event(subject(moment), payload) do
      {:ok, _seq} ->
        Map.put(moment, "announced", true)

      {:error, reason} ->
        if Ledger.enabled?() do
          Ledger.seed_receipt(
            new_id("tmn"),
            "learning.teachable.announce_failed",
            "failed",
            "announce to #{subject(moment)} failed: #{inspect(reason)}",
            moment["moment_id"]
          )
        end

        Map.merge(moment, %{"announced" => false, "announce_error" => inspect(reason)})
    end
  end

  # ------------------------------------------------------------------
  # Governed pull (§3.2 leg 3)

  @doc """
  Pull a moment's body under governance. The delivery is
  ledgered BEFORE the body is released (the P-ES-5 shape: a
  delivery that cannot be recorded is not made). A puller the
  moment does not target is refused, and the refusal is
  ledgered — a refused pull is itself a record.
  """
  def pull(moment_id, puller_surface) do
    if Ledger.enabled?() do
      case Store.fetch_teachable(moment_id) do
        {:ok, moment} ->
          if entitled?(moment, puller_surface) do
            delivery_id = new_id("tmd")

            detail =
              Jason.encode!(%{
                "moment_id" => moment_id,
                "puller" => puller_surface,
                "transport" => "host-pull"
              })

            case Ledger.seed_receipt(delivery_id, "learning.teachable.delivered", "delivered", detail, moment_id) do
              :ok -> {:ok, Map.put(moment, "delivery_ref", "ledger://receipts/" <> delivery_id)}
              {:error, _} = error -> error
            end
          else
            Ledger.seed_receipt(
              new_id("tmf"),
              "learning.teachable.pull_refused",
              "refused",
              Jason.encode!(%{"moment_id" => moment_id, "puller" => puller_surface, "reason" => "not-entitled"}),
              moment_id
            )

            {:error, :not_entitled}
          end

        :none ->
          {:error, :not_found}

        {:error, _} = error ->
          error
      end
    else
      {:error, :ledger_disabled}
    end
  end

  # ------------------------------------------------------------------
  # ACP file-drop leg (§3.2 leg 4 — degraded, marked)

  @doc """
  The ACP leg, exactly as designed: a file drop into a workspace
  at `teachable-moments/<moment_id>.json`, receipted with
  `transport: "acp-file-drop"` so no consumer mistakes it for
  the governed path. It is a file in a workspace, not a message
  to an agent — ACP's catalogue is frozen at six tools and has
  no push (§3.2 leg 4, census P-ES-16).
  """
  def file_drop(moment_id, workspace_root, requester_surface \\ nil)
      when is_binary(moment_id) and is_binary(workspace_root) do
    if not Regex.match?(~r/^[A-Za-z0-9][A-Za-z0-9-]*$/, moment_id) or
         Path.expand(workspace_root) == "/" do
      {:error, :invalid_file_drop_target}
    else
    if Ledger.enabled?() do
      case Store.fetch_teachable(moment_id) do
        {:ok, moment} ->
          dir = Path.join(workspace_root, "teachable-moments")
          path = Path.join(dir, moment_id <> ".json")

          if entitled?(moment, requester_surface) do
            # Receipt first (the pull shape): a drop whose receipt
            # fails never lands an unledgered file.
            with :ok <-
                   Ledger.seed_receipt(
                     new_id("tmx"),
                     "learning.teachable.file_drop",
                     "dropped",
                     Jason.encode!(%{
                       "moment_id" => moment_id,
                       "requester" => requester_surface,
                       "transport" => "acp-file-drop",
                       "path" => path
                     }),
                     moment_id
                 ),
                 :ok <- File.mkdir_p(dir),
                 :ok <- File.write(path, Jason.encode!(moment, pretty: true)) do
              {:ok, path}
            end
          else
            Ledger.seed_receipt(
              new_id("tmx"),
              "learning.teachable.file_drop_refused",
              "refused",
              Jason.encode!(%{"moment_id" => moment_id, "requester" => requester_surface, "reason" => "not-entitled"}),
              moment_id
            )

            {:error, :not_entitled}
          end

        :none ->
          {:error, :not_found}

        {:error, _} = error ->
          error
      end
    else
      {:error, :ledger_disabled}
    end
    end
  end

  # ------------------------------------------------------------------
  # Receiver obligations (§3.3)

  @doc """
  Obligations 1–2: verify, then file. The receiver resolves every
  evidence ref and checks the lesson against the content rules;
  the filed receipt (`learning.teachable.received`, correlation =
  moment_id) names the verdict — `accepted`, or
  `declined-unverifiable` when a ref does not resolve (the
  design's named decline).
  """
  def verify_and_file(moment, receiver_surface) do
    if Ledger.enabled?() do
      do_verify_and_file(moment, receiver_surface)
    else
      {:error, :ledger_disabled}
    end
  end

  defp do_verify_and_file(moment, receiver_surface) do
    broken = Enum.reject(moment["evidence_refs"] || [], &(Ledger.resolve_evidence(&1) != :unresolvable))

    content =
      case ContentPolicy.check_body(moment["lesson"] || %{}) do
        :ok -> :ok
        {:error, _} -> :bad_content
      end

    verdict =
      cond do
        broken != [] -> "declined-unverifiable"
        content == :bad_content -> "declined-content"
        true -> "accepted"
      end

    detail =
      Jason.encode!(%{
        "moment_id" => moment["moment_id"],
        "receiver" => receiver_surface,
        "verdict" => verdict,
        "broken_refs" => broken
      })

    case Ledger.seed_receipt(new_id("tmr"), "learning.teachable.received", verdict, detail, moment["moment_id"]) do
      :ok -> {:ok, verdict}
      {:error, _} = error -> error
    end
  end

  @doc """
  Obligation 3, the act: the receiver applied the lesson inside
  `receiver_episode_id` (whose record cites the moment in its
  task_shape — the caller's side of the contract). Ledgered as
  `learning.teachable.applied`. When the receiver episode earned
  a verifier/gate outcome (`opts[:receiver_verdict]`), this also
  writes the `downstream` outcome on the moment's source episode
  (§1.3.1 class 3): the credit edge by which a lesson that
  helped is known.
  """
  def record_application(moment, receiver_episode_id, opts \\ []) do
    if Ledger.enabled?() do
      with :ok <- require_receiver_evidence(moment, receiver_episode_id, opts) do
        applied_id = new_id("tma")

        detail =
          Jason.encode!(%{
            "moment_id" => moment["moment_id"],
            "receiver_episode_id" => receiver_episode_id
          })

        with :ok <-
               Ledger.seed_receipt(applied_id, "learning.teachable.applied", "applied", detail, receiver_episode_id) do
          case maybe_downstream_credit(moment, receiver_episode_id, applied_id, opts) do
            :ok -> {:ok, "ledger://receipts/" <> applied_id}
            {:ok, _outcome} -> {:ok, "ledger://receipts/" <> applied_id}
            {:error, _} = error -> error
          end
        end
      end
    else
      {:error, :ledger_disabled}
    end
  end

  # Downstream credit may only rest on a receiver episode that
  # exists and whose effective outcome actually is the claimed
  # verdict — never on the caller's assertion alone.
  defp require_receiver_evidence(_moment, _receiver_episode_id, opts) when opts == [], do: :ok

  defp require_receiver_evidence(moment, receiver_episode_id, opts) do
    case opts[:receiver_verdict] do
      nil ->
        :ok

      verdict ->
        with {:ok, episode} <- fetch_receiver(receiver_episode_id),
             {:ok, effective} <- Learning.effective_outcome(receiver_episode_id),
             :ok <- require_moment_citation(moment, episode, receiver_episode_id) do
          case effective do
            %{"verdict" => ^verdict} -> :ok
            _ -> {:error, {:receiver_verdict_unverified, receiver_episode_id, verdict}}
          end
        end
    end
  end

  # Downstream credit requires the receiver episode itself to
  # cite this moment (its task_shape consulted list, its
  # evidence refs, or a prior teachable receipt under its
  # correlation) — a scored passing episode paired with any
  # unrelated moment mints no credit on the moment's source.
  defp require_moment_citation(moment, episode, receiver_episode_id) do
    moment_id = moment["moment_id"]

    if cites_moment?(episode, moment_id) or
         prior_teachable_receipt?(receiver_episode_id, moment_id) do
      :ok
    else
      {:error, {:receiver_did_not_cite_moment, receiver_episode_id, moment_id}}
    end
  end

  defp prior_teachable_receipt?(receiver_episode_id, moment_id)
       when is_binary(moment_id) do
    case Ledger.receipts_for_correlation(receiver_episode_id, 200) do
      {:ok, rows} ->
        Enum.any?(rows, fn r ->
          r["tool"] in [
            "learning.teachable.applied",
            "learning.teachable.received",
            "learning.teachable.delivered"
          ] and receipt_cites_moment?(r["detail"], moment_id)
        end)

      _ ->
        false
    end
  end

  defp prior_teachable_receipt?(_, _), do: false

  @doc """
  Does an episode record cite this moment? (pure) The episode's
  task_shape (the consulted list the §6 detector reads, among
  other shapes) and evidence refs are searched for the moment
  id — in bare, `moment:`-prefixed or ledger-ref form.
  """
  def cites_moment?(episode, moment_id) when is_map(episode) and is_binary(moment_id) do
    shape_text = Jason.encode!(episode["task_shape"] || %{})
    refs_text = Jason.encode!(episode["evidence_refs"] || [])
    token?(shape_text, moment_id) or token?(refs_text, moment_id)
  rescue
    _ -> false
  end

  # Exact-token match: tm-123 does not cite-match tm-1234, and a
  # moment_id embedded in prose still matches as a whole token.
  defp token?(text, moment_id) do
    text
    |> String.split(~r/[^A-Za-z0-9-]+/)
    |> Enum.member?(moment_id)
  end

  defp receipt_cites_moment?(detail, moment_id) when is_binary(detail) do
    case Jason.decode(detail) do
      {:ok, %{"moment_id" => id}} -> id == moment_id
      _ -> token?(detail, moment_id)
    end
  end

  defp receipt_cites_moment?(_detail, _moment_id), do: false

  def cites_moment?(_, _), do: false

  defp fetch_receiver(id) do
    case Store.fetch_episode(id) do
      {:ok, _} = ok -> ok
      :none -> {:error, :receiver_episode_not_found}
      {:error, _} = error -> error
    end
  end

  defp maybe_downstream_credit(moment, receiver_episode_id, applied_id, opts) do
    verdict = opts[:receiver_verdict]
    source_episode = moment["source_episode_id"]

    if verdict in ["pass", "partial"] and is_binary(source_episode) do
      Learning.record_outcome(%{
        "episode_id" => source_episode,
        "scorer_kind" => "downstream",
        "scorer_id" => receiver_episode_id,
        "verdict" => verdict,
        "evidence_refs" => ["ledger://receipts/" <> applied_id]
      })
    else
      :ok
    end
  end

  @doc "Obligation 3, the decline: ledgered with its reason — silence is the only breach (§3.3)."
  def record_decline(moment, receiver_surface, reason) do
    if Ledger.enabled?() do
      detail =
        Jason.encode!(%{
          "moment_id" => moment["moment_id"],
          "receiver" => receiver_surface,
          "reason" => reason
        })

      case Ledger.seed_receipt(new_id("tmx"), "learning.teachable.declined", "declined", detail, moment["moment_id"]) do
        :ok -> {:ok, "declined"}
        {:error, _} = error -> error
      end
    else
      {:error, :ledger_disabled}
    end
  end

  defp new_id(prefix) do
    prefix <>
      "-" <>
      Integer.to_string(:os.system_time(:millisecond)) <>
      "-" <> (:crypto.strong_rand_bytes(3) |> Base.encode16(case: :lower))
  end
end
