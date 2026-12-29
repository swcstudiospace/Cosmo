defmodule CosmoHost.Storefront.Gates do
  @moduledoc """
  Restriction / gating checks (DESIGN §3.2): three distinct gate
  kinds — category approval, brand approval, ASIN restriction —
  never conflated. Gate state is only ever the result of a live
  query: an SP-API Listings Restrictions call when credentials
  exist, or, in paper mode, a recorded human check against Seller
  Central with timestamp and checker. Results carry `checked_at`
  and a TTL (default 24 h); stale results are displayed as stale
  and block the `landed` transitions that depend on them. There is
  no static gated-brands list anywhere in this design.

  A gate check is evidence, never an approval grant: recording
  `approved` records what the live query returned, it does not
  confer approval.
  """

  alias CosmoHost.Connections.SpApi
  alias CosmoHost.Continuum
  alias CosmoHost.Storefront.{Config, Ledger}

  @gate_kinds ["category", "brand", "asin"]
  @states ["approved", "required", "closed_to_applications", "unknown"]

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

  @doc """
  Record a gate check (`store_gate_check`). In paper mode the state
  is the human checker's recorded observation from Seller Central;
  with SP-API credentials and `"via" => "spapi"` the state comes
  from the Listings Restrictions response. Per-gate configurables
  default from `storefront_config` and may be overridden per check
  with the override's source recorded (§3.2).
  """
  def check(args) do
    with {:ok, subject} <- req_string(args, "subject"),
         {:ok, gate_kind} <- req_string(args, "gate_kind"),
         :ok <- check_kind(gate_kind),
         {:ok, state, source} <- resolve_state(args),
         :ok <- check_checker(args, source),
         {:ok, ttl_hours} <- ttl_hours(),
         {:ok, config_used} <- config_used(args) do
      checked_at = DateTime.utc_now()

      record = %{
        "check_id" => unique_id("gate"),
        "account_ref" => args["account_ref"] || "amazon.com.au-seller",
        "subject" => subject,
        "gate_kind" => gate_kind,
        "state" => state,
        "config_used" => config_used,
        "source" => source,
        "checker" => checker(args),
        "checked_at" => DateTime.to_iso8601(checked_at),
        "ttl_until" =>
          checked_at |> DateTime.add(ttl_hours * 3600, :second) |> DateTime.to_iso8601()
      }

      {:ok, _} = Ledger.insert("storefront_gate_checks", record)

      {:ok,
       %{
         "tool" => "store_gate_check",
         "ok" => true,
         "gate_check" => record,
         "note" => "a gate check is evidence of a live query result, never an approval grant"
       }}
    end
  end

  # F-25/F-119: a manual (Seller Central) check must carry a
  # checker identity — supplied empty/non-string OR omitted
  # entirely, the check is refused by name rather than stored as
  # an anonymous approval (the default tool actor is a system
  # identity, not the human who checked). The stored identity is
  # `checker(args)` (the supplied checker, else the tool actor),
  # recorded on the F-5 ledger column.
  defp check_checker(args, "seller_central_manual") do
    cond do
      # F-124: whitespace-only is not an identity either.
      is_binary(args["checker"]) and String.trim(args["checker"]) != "" ->
        :ok

      is_binary(args["actor"]) and String.trim(args["actor"]) != "" ->
        :ok

      true ->
        {:error,
         "checker_required: a manual gate check must name its checker (a non-empty \"checker\" identity, DESIGN §3.2) (F-25/F-119)"}
    end
  end

  defp check_checker(_args, _source), do: :ok

  # F-102: the TTL comes from versioned config; a malformed row
  # (nil, string, float) must refuse by name, never raise inside
  # DateTime.add/3 in the middle of a tool call.
  defp ttl_hours do
    case Config.get("gate_ttl_hours") do
      hours when is_integer(hours) and hours > 0 ->
        {:ok, hours}

      other ->
        {:error,
         "gate_ttl_hours config must be a positive integer number of hours, got: #{inspect(other)} (F-102)"}
    end
  end

  defp check_kind(kind) do
    if kind in @gate_kinds,
      do: :ok,
      else: {:error, "gate_kind must be one of: #{Enum.join(@gate_kinds, ", ")}"}
  end

  defp resolve_state(args) do
    cond do
      args["via"] == "spapi" and SpApi.configured?() ->
        case SpApi.listings_restrictions(args["subject"]) do
          {:ok, %{"state" => state}} when state in @states ->
            {:ok, state, "spapi"}

          {:ok, _other} ->
            {:error, "SP-API restrictions response carried no recognised state"}

          {:error, error} ->
            {:error, error}
        end

      args["via"] == "spapi" ->
        {:error,
         "SP-API is not configured (mode is paper): record the human Seller Central check instead — never present a paper check as an SP-API result"}

      true ->
        case args["state"] do
          state when state in @states -> {:ok, state, "seller_central_manual"}
          _ -> {:error, "state must be one of: #{Enum.join(@states, ", ")}"}
        end
    end
  end

  defp config_used(args) do
    defaults = Config.get("gate_defaults")

    case args["config"] do
      nil ->
        {:ok, defaults}

      overrides when is_map(overrides) ->
        case args["config_source"] do
          source when is_binary(source) and source != "" ->
            {:ok,
             defaults
             |> Map.merge(overrides)
             |> Map.put("override_source", source)}

          _ ->
            {:error,
             "config overrides require config_source (the in-account application text the override came from, DESIGN §3.2)"}
        end

      _ ->
        {:error, "config must be an object of per-gate configurables"}
    end
  end

  @doc "Fresh (within TTL) gate checks for any of the given subjects, newest first."
  def fresh_checks(subjects) do
    now_iso = now()

    Ledger.filter("storefront_gate_checks", fn check ->
      check["subject"] in subjects and check["ttl_until"] > now_iso
    end)
    |> Enum.sort_by(fn check -> check["checked_at"] || "" end, :desc)
  end

  @doc "The freshest gate state for one (subject, kind), or nil when stale/unchecked."
  def fresh_state(subject, gate_kind) do
    fresh_checks([subject])
    |> Enum.filter(fn check -> check["gate_kind"] == gate_kind end)
    |> Enum.max_by(fn check -> check["checked_at"] || "" end, fn -> nil end)
    |> case do
      nil -> nil
      check -> check["state"]
    end
  end

  @doc "Every recorded gate check for a subject, stale ones marked."
  def checks_for(subject) do
    now_iso = now()

    Ledger.filter("storefront_gate_checks", fn check -> check["subject"] == subject end)
    |> Enum.sort_by(fn check -> check["checked_at"] || "" end, :desc)
    |> Enum.map(fn check -> Map.put(check, "stale", check["ttl_until"] <= now_iso) end)
  end

  @doc "The actor name a manual check is recorded under (paper mode names its checker)."
  def checker(args) do
    # F-130: the recorded identity is the first non-blank of
    # checker/actor — a blank checker must not shadow a real
    # actor and be stored as an empty checker.
    cond do
      is_binary(args["checker"]) and String.trim(args["checker"]) != "" ->
        String.trim(args["checker"])

      is_binary(args["actor"]) and String.trim(args["actor"]) != "" ->
        String.trim(args["actor"])

      true ->
        actor(args)
    end
  end
end
