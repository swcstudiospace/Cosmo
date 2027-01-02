defmodule CosmoHost.Agent.Hook do
  @moduledoc """
  A guard the turn kernel asks at its hook points. Every callback is optional;
  `CosmoHost.Agent.Hooks` composes the guards of a session.

  A crashing `before_tool` guard denies the call; a crashing `before_model`,
  `stop`, `after_tool` or lifecycle guard is ignored. `after_tool`, `before_turn`,
  `after_turn` and `on_session_start` are session-side hooks: policy denials still
  win and observers never run as policy guards.
  """

  @type call :: %{id: String.t(), name: String.t(), args: map(), class: String.t() | nil}

  @type result :: %{
          required(:id) => String.t() | nil,
          required(:name) => String.t() | nil,
          required(:ok) => boolean() | nil,
          required(:content) => term(),
          optional(:args) => map(),
          optional(:status) => String.t() | nil,
          optional(:why) => String.t() | nil
        }

  @type usage :: %{String.t() => number() | map()}

  @type context :: %{
          session_id: String.t(),
          turn: non_neg_integer(),
          kind: String.t(),
          branch: String.t(),
          depth: non_neg_integer(),
          mode: String.t(),
          turn_records: [map()],
          usage: usage(),
          plan: [map()],
          nudged: MapSet.t(String.t()),
          tools: [CosmoHost.Agent.Tools.tool()],
          budgets: map(),
          elapsed_ms: non_neg_integer(),
          jobs: [String.t()],
          subagents: [String.t()]
        }

  @doc "Before each model request; `{:stop, reason}` ends the turn."
  @callback before_model(context()) :: :cont | {:stop, String.t()}

  @doc "Before each call is journalled and run."
  @callback before_tool(call(), context()) ::
              :cont | {:rewrite, map()} | {:ask, String.t()} | {:deny, String.t()}

  @doc "Before the turn stops; `{:continue, note}` sends the note back, once per turn."
  @callback stop(context()) :: :cont | {:continue, String.t()}

  @doc """
  After a tool result is known; `{:rewrite, map}` merges field-wise into the
  result (allowed fields `:content`, `:status`, `:why`, `:ok`).
  """
  @callback after_tool(result(), context()) :: :cont | {:rewrite, map()}

  @doc "Before a turn opens; `{:stop, reason}` refuses the turn."
  @callback before_turn(context()) :: :cont | {:stop, String.t()}

  @doc "After a turn closes; `{:rewrite, map}` merges field-wise into the outcome."
  @callback after_turn(context(), map()) :: :cont | {:rewrite, map()}

  @doc "When a session process starts; optional metadata updates."
  @callback on_session_start(context()) :: :cont | {:rewrite, map()}

  @optional_callbacks before_model: 1,
                      before_tool: 2,
                      stop: 1,
                      after_tool: 2,
                      before_turn: 1,
                      after_turn: 2,
                      on_session_start: 1
end
