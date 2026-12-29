defmodule CosmoHost.Storefront.Upsell do
  @moduledoc """
  The Upsell Planner (DESIGN §1.6/§10): ranked, margin-forecast
  upsell plans over **tagged** listings — tag-gated discovery (§9):
  no tag, no plan; the planner never scans raw listings. It
  outputs plans, never applied changes; execution is a human act
  recorded as the plan node's LAND transition with evidence.

  Every actionable plan passes the promotion-overlap hard guard:
  the stacked discount across all live/planned vehicles in the
  window is computed, and a plan that would push an ASIN below its
  margin floor is emitted `blocked` with the conflicting vehicles
  named — it cannot be marked actionable until the overlap is
  removed or Ove signs off the stacked margin in the plan record.
  """

  alias CosmoHost.Continuum
  alias CosmoHost.Storefront.{Config, Ledger, Native, Nodes, Tags}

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
  Generate ranked upsell plans for a listing (`store_upsell_plan`).
  Mechanics are considered only when the listing's tags make them
  eligible; each considered mechanic's forecast comes from the
  upsell crate over the listing's latest margin evaluation.
  Mechanics that cannot be planned (missing assumption inputs, no
  evaluation) are reported under `skipped` with the reason — never
  silently dropped.
  """
  def plan(args) do
    with {:ok, listing_id} <- req_string(args, "listing_id"),
         {:ok, listing} <- fetch_listing(listing_id) do
      tags = Tags.current_assignments(listing_id)
      economics = economics_for(listing)

      candidates =
        []
        |> consider_sns(listing, tags, economics, args)
        |> consider_aplus(listing, tags, economics, args)
        |> consider_bundles(listing, tags, economics, args)
        |> consider_coupon(listing, tags, economics, args)

      {planned, skipped} =
        Enum.split_with(candidates, fn c -> match?({:ok, _}, c) end)

      plans =
        planned
        |> Enum.map(fn {:ok, plan} -> plan end)
        |> Enum.sort_by(fn p -> -(p["forecast"]["forecast_net_cents"] || 0) end)
        |> Enum.with_index(1)
        |> Enum.map(fn {plan, rank} -> emit_plan(listing, plan, rank, args) end)

      {:ok,
       %{
         "tool" => "store_upsell_plan",
         "ok" => true,
         "listing_id" => listing_id,
         "plans" => plans,
         "skipped" =>
           Enum.map(skipped, fn {:skip, mechanic, reason} ->
             %{"mechanic" => mechanic, "reason" => reason}
           end),
         "note" => "the planner plans; it never applies a plan (DESIGN §10)"
       }}
    end
  end

  defp fetch_listing(listing_id) do
    case Ledger.get("storefront_listings", listing_id) do
      nil -> {:error, "not_found: no listing #{listing_id}"}
      listing -> {:ok, listing}
    end
  end

  defp has_tag?(tags, facet, tag) do
    Enum.any?(tags, fn t -> t["facet"] == facet and t["tag"] == tag end)
  end

  defp tag_provenance(tags, facet, tag) do
    case Enum.find(tags, fn t -> t["facet"] == facet and t["tag"] == tag end) do
      nil -> nil
      assignment -> assignment["provenance"]
    end
  end

  # The economics the crate forecasts over, assembled from the
  # listing candidate's latest margin evaluation. Nil when the
  # candidate was never evaluated — mechanics then skip with the
  # reason rather than forecasting over invented numbers.
  defp economics_for(listing) do
    evaluation =
      Ledger.filter("storefront_margin_evaluations", fn e ->
        e["candidate_id"] == listing["candidate_id"]
      end)
      |> Enum.max_by(fn e -> e["at"] || "" end, fn -> nil end)

    case evaluation do
      nil ->
        nil

      %{"detail" => detail} when is_map(detail) ->
        sell = detail["sell"] || %{}

        %{
          "price_cents" => listing["price_aud"],
          "revenue_ex_gst_cents" => sell["revenue_ex_gst_cents"],
          "economic_landed_cents" => evaluation["economic_landed_aud"],
          "referral_cents" => sell["referral_cents"],
          "fba_cents" => sell["fba_cents"],
          "other_deductions_cents" =>
            (sell["storage_cents"] || 0) + (sell["plan_cents_per_unit"] || 0) +
              (sell["returns_cents"] || 0) + (sell["compliance_cost_cents"] || 0) +
              (sell["removal_cents"] || 0) + (sell["disposal_cents"] || 0),
          "margin_bp" => detail["margin_bp"]
        }

      _ ->
        nil
    end
  end

  defp need_economics(nil, mechanic),
    do:
      {:skip, mechanic,
       "no margin evaluation for the listing's candidate — forecasts need evaluated economics"}

  defp need_economics(economics, _mechanic), do: {:ok, economics}

  defp consider_sns(acc, listing, tags, economics, args) do
    mechanic = "subscribe_and_save"

    cond do
      # The §9 S&S set is replenishable AND sns_eligible AND NOT
      # receipt-only stock — receipt-only listings are excluded
      # outright, however they are tagged.
      has_tag?(tags, "risk", "receipt_only_stock") ->
        acc ++
          [{:skip, mechanic, "receipt-only stock is excluded from Subscribe & Save (DESIGN §9)"}]

      not has_tag?(tags, "replenishment", "replenishable") ->
        acc ++ [{:skip, mechanic, "listing is not tagged replenishment:replenishable"}]

      not has_tag?(tags, "offer", "sns_eligible") ->
        acc ++ [{:skip, mechanic, "listing is not tagged offer:sns_eligible"}]

      not String.starts_with?(
        tag_provenance(tags, "replenishment", "replenishable") || "",
        "human:"
      ) ->
        acc ++
          [
            {:skip, mechanic,
             "replenishable tag is not human-confirmed — the planner may not act on an inferred replenishment tag (DESIGN §9)"}
          ]

      not has_tag?(tags, "channel", "fba") ->
        acc ++ [{:skip, mechanic, "S&S requires FBA (DESIGN §10)"}]

      true ->
        case need_economics(economics, mechanic) do
          {:skip, _, _} = skip ->
            acc ++ [skip]

          {:ok, econ} ->
            funding_bp =
              cond do
                has_tag?(tags, "offer", "sns_funded_10") -> 1000
                true -> 500
              end

            request = %{
              "economics" => econ,
              "seller_funding_bp" => funding_bp,
              "items_in_delivery" => args["items_in_delivery"] || 1,
              "retention_curve" => args["retention_curve"]
            }

            case Native.call(&Native.Upsell.sns_forecast/1, request) do
              {:ok, forecast} ->
                acc ++
                  [
                    {:ok,
                     plan_candidate(
                       listing,
                       mechanic,
                       forecast,
                       %{
                         "replenishable_human_confirmed" => true,
                         "in_stock_rate_bp" => args["in_stock_rate_bp"],
                         "funding_bp" => funding_bp
                       },
                       %{"kind" => "sns", "discount_bp" => funding_bp},
                       sns_checklist()
                     )}
                  ]

              {:error, error} ->
                acc ++ [{:skip, mechanic, error}]
            end
        end
    end
  end

  defp consider_aplus(acc, listing, tags, economics, args) do
    mechanic = "aplus_cross_sell"
    _ = tags

    cond do
      listing["brand_registry"] != true ->
        acc ++
          [
            {:skip, mechanic,
             "A+ Content requires Brand Registry (own brand); for resold brands this mechanic is unavailable and the planner says so (DESIGN §10)"}
          ]

      true ->
        case need_economics(economics, mechanic) do
          {:skip, _, _} = skip ->
            acc ++ [skip]

          {:ok, econ} ->
            request = %{
              "economics" => econ,
              "sessions" => args["sessions"],
              "conversion_bp" => args["conversion_bp"],
              "lift_bp" => args["lift_bp"]
            }

            case Native.call(&Native.Upsell.aplus_forecast/1, request) do
              {:ok, forecast} ->
                acc ++
                  [
                    {:ok,
                     plan_candidate(
                       listing,
                       mechanic,
                       forecast,
                       %{"brand_registry" => true},
                       %{"kind" => "aplus", "discount_bp" => 0},
                       aplus_checklist()
                     )}
                  ]

              {:error, error} ->
                acc ++ [{:skip, mechanic, error}]
            end
        end
    end
  end

  defp consider_bundles(acc, listing, _tags, economics, args) do
    mechanic = "virtual_bundle"

    case need_economics(economics, mechanic) do
      {:skip, _, _} = skip ->
        acc ++ [skip]

      {:ok, econ} ->
        pairs = bundle_pairs_involving(listing["listing_id"])

        if pairs == [] do
          acc ++
            [
              {:skip, mechanic,
               "no bundle pair involves this listing (tag-gated discovery: bundle_anchor × complementary_pair, DESIGN §9)"}
            ]
        else
          Enum.reduce(pairs, acc, fn pair, acc2 ->
            other_id = if pair["a"] == listing["listing_id"], do: pair["b"], else: pair["a"]

            case fetch_listing(other_id) do
              {:error, _} ->
                acc2 ++ [{:skip, mechanic, "pair partner #{other_id} is not a listing"}]

              {:ok, other} ->
                other_econ = economics_for(other)

                if is_nil(other_econ) do
                  acc2 ++ [{:skip, mechanic, "pair partner #{other_id} has no margin evaluation"}]
                else
                  request = %{
                    "components" => [econ, other_econ],
                    "discount_bp" => args["bundle_discount_bp"] || 200,
                    "bundle_referral_bp" => args["bundle_referral_bp"] || 1300,
                    "attach_share_bp" => args["attach_share_bp"],
                    "cannibalised_share_bp" => args["cannibalised_share_bp"],
                    "bundle_buyers" => args["bundle_buyers"]
                  }

                  case Native.call(&Native.Upsell.bundle_forecast/1, request) do
                    {:ok, forecast} ->
                      acc2 ++
                        [
                          {:ok,
                           plan_candidate(
                             listing,
                             mechanic,
                             forecast,
                             %{"pair" => pair},
                             %{"kind" => "bundle", "discount_bp" => request["discount_bp"]},
                             bundle_checklist()
                           )}
                        ]

                    {:error, error} ->
                      acc2 ++ [{:skip, mechanic, error}]
                  end
                end
            end
          end)
        end
    end
  end

  defp bundle_pairs_involving(listing_id) do
    assignments =
      Tags.current_assignments()
      |> Enum.map(fn row ->
        %{"subject" => row["subject"], "facet" => row["facet"], "tag" => row["tag"]}
      end)

    case Native.call(&Native.Tags.bundle_pairs/1, %{"assignments" => assignments}) do
      {:ok, %{"pairs" => pairs}} ->
        Enum.filter(pairs, fn p -> p["a"] == listing_id or p["b"] == listing_id end)

      _ ->
        []
    end
  end

  defp consider_coupon(acc, listing, tags, economics, args) do
    mechanic = "coupon"

    cond do
      not has_tag?(tags, "offer", "coupon_candidate") ->
        acc ++ [{:skip, mechanic, "listing is not tagged offer:coupon_candidate"}]

      true ->
        case need_economics(economics, mechanic) do
          {:skip, _, _} = skip ->
            acc ++ [skip]

          {:ok, econ} ->
            request = %{
              "economics" => econ,
              "fee_fixed_cents" => args["coupon_fee_fixed_cents"],
              "fee_bp" => args["coupon_fee_bp"],
              "attributed_sales_cents" => args["coupon_attributed_sales_cents"],
              "attributed_orders" => args["coupon_attributed_orders"],
              "discount_bp" => args["coupon_discount_bp"]
            }

            case Native.call(&Native.Upsell.coupon_forecast/1, request) do
              {:ok, forecast} ->
                acc ++
                  [
                    {:ok,
                     plan_candidate(
                       listing,
                       mechanic,
                       forecast,
                       %{"fee_label" => forecast["fee_label"]},
                       %{"kind" => "coupon", "discount_bp" => args["coupon_discount_bp"] || 0},
                       coupon_checklist()
                     )}
                  ]

              {:error, error} ->
                acc ++ [{:skip, mechanic, error}]
            end
        end
    end
  end

  defp plan_candidate(listing, mechanic, forecast, eligibility, vehicle, checklist) do
    %{
      "listing" => listing,
      "mechanic" => mechanic,
      "forecast" => forecast,
      "eligibility" => eligibility,
      "vehicle" => vehicle,
      "checklist" => checklist
    }
  end

  # Emit one plan: overlap guard first, then the ledger record and
  # the plan node (proposed → active; gated when actionable, held
  # when the guard blocks).
  defp emit_plan(listing, plan, rank, args) do
    plan_id = unique_id("plan")
    node_id = Nodes.upsell_node(plan_id)
    econ = economics_for(listing)

    vehicles = [plan["vehicle"]] ++ (args["planned_vehicles"] || [])

    overlap =
      case Native.call(&Native.Upsell.overlap_check/1, %{
             "vehicles" => vehicles,
             "margin_floor_bp" => Config.get("kill_thresholds")["margin_floor_bp"],
             "current_margin_bp" => (econ && econ["margin_bp"]) || 0
           }) do
        {:ok, result} ->
          result

        {:error, _} ->
          %{"overlap_guard" => "blocked", "detail" => "overlap guard could not be computed"}
      end

    record = %{
      "plan_id" => plan_id,
      "node_id" => node_id,
      "listing_id" => listing["listing_id"],
      "mechanic" => plan["mechanic"],
      "rank" => rank,
      "forecast" => plan["forecast"],
      "eligibility" => plan["eligibility"],
      "overlap_guard" => overlap["overlap_guard"],
      "overlap_detail" => overlap,
      "execution_checklist" => plan["checklist"],
      "at" => now()
    }

    {:ok, _} = Ledger.insert("storefront_upsell_plans", record)

    {:ok, _} =
      Nodes.ensure(node_id, "#{plan["mechanic"]} plan for #{listing["listing_id"]}", actor(args))

    {:ok, _} = Nodes.transition(node_id, %{"type" => "ACTIVATE"})

    cond do
      plan["forecast"]["refused"] == true ->
        Nodes.transition(node_id, %{
          "type" => "HOLD",
          "reason" => plan["forecast"]["refusal_reason"]
        })

      overlap["overlap_guard"] == "blocked" ->
        Nodes.transition(node_id, %{
          "type" => "HOLD",
          "reason" => "promotion-overlap guard: #{overlap["detail"]}"
        })

      true ->
        Nodes.transition(node_id, %{
          "type" => "GATE",
          "question" =>
            "human execution of the #{plan["mechanic"]} plan in Seller Central (plans are never auto-applied)"
        })
    end

    Map.put(record, "node_phase", phase_of(node_id))
  end

  defp phase_of(node_id) do
    case Nodes.state(node_id) do
      {:ok, state} -> state
      _ -> nil
    end
  end

  @doc "Read a plan with its forecast, overlap-guard result and checklist (`store_upsell_get`)."
  def get(args) do
    with {:ok, plan_id} <- req_string(args, "plan_id") do
      case Ledger.get("storefront_upsell_plans", plan_id) do
        nil ->
          {:error, "not_found: no upsell plan #{plan_id}"}

        plan ->
          {:ok,
           %{
             "tool" => "store_upsell_get",
             "ok" => true,
             "plan" => Map.put(plan, "node_phase", phase_of(plan["node_id"]))
           }}
      end
    end
  end

  # ------------------------------------------------------------------
  # Seller Central execution checklists (DESIGN §10: where Amazon
  # provides no API, the plan carries the exact manual checklist).

  defp sns_checklist do
    [
      "Seller Central → Growth → Subscribe & Save: confirm the SKU is enrolled",
      "Set seller funding to the planned level (5% default test; 10% only for high-headroom heroes)",
      "Confirm in-stock rate >90% before enrolment",
      "Record the enrolment date and funding setting back into the plan record"
    ]
  end

  defp aplus_checklist do
    [
      "Seller Central → Advertising → A+ Content Manager: open the ASIN's A+ project",
      "Add the comparison-chart module with the planned good/better/best sibling ladder (own brand only)",
      "Use only the brand's own images and copy — never another brand's (§3.4.4)",
      "Submit for Amazon review; record the approval back into the plan record"
    ]
  end

  defp bundle_checklist do
    [
      "Seller Central → Growth → Virtual Bundles: create the bundle (no API exists for this surface)",
      "Title must contain \"Bundle\"; first bullet names the contents; main image shows every component and nothing else",
      "Price the bundle at the planned discount (1–5% below the sum of parts)",
      "Confirm every component is buyable alone, same fulfilment type, condition New",
      "Record the bundle ASIN back into the plan record"
    ]
  end

  defp coupon_checklist do
    [
      "Seller Central → Advertising → Coupons: read the live AU fee from the coupons dashboard before any launch (the AUD schedule is not published; the plan's fee figure is unverified until read there)",
      "Set the planned discount, budget and window",
      "Check the overlap guard result in the plan record before launching — coupons stack with concurrent promotions",
      "Record the coupon reference back into the plan record"
    ]
  end
end
