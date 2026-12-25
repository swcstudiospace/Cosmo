defmodule CosmoHost.Agent.Hook do
  @moduledoc """
  A guard the turn kernel asks at its hook points. Every callback is optional;
  `CosmoHost.Agent.Hooks` composes the guards of a session.

  A crashing `before_tool` guard denies the call; a crashing `before_model` or
  `stop` guard is ignored.
  """

  @type call :: %{id: String.t(), name: String.t(), args: map(), class: String.t() | nil}

  @type usage :: %{String.t() => non_neg_integer()}

  @type context :: %{
          session_id: String.t(),
          turn: pos_integer(),
          kind: String.t(),
          depth: non_neg_integer(),
          mode: String.t(),
          turn_records: [map()],
          usage: %{String.t() => usage()},
          plan: [map()],
          nudged: MapSet.t(String.t()),
          tools: [CosmoHost.Agent.Tools.tool()],
          budgets: map(),
          elapsed_ms: non_neg_integer()
        }

  @doc "Before each model request; `{:stop, reason}` ends the turn."
  @callback before_model(context()) :: :cont | {:stop, String.t()}

  @doc "Before each call is journalled and run."
  @callback before_tool(call(), context()) ::
              :cont | {:rewrite, map()} | {:ask, String.t()} | {:deny, String.t()}

  @doc "Before the turn stops; `{:continue, note}` sends the note back, once per turn."
  @callback stop(context()) :: :cont | {:continue, String.t()}

  @optional_callbacks before_model: 1, before_tool: 2, stop: 1
end
