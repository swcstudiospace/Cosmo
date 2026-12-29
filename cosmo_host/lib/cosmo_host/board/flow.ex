defmodule CosmoHost.Board.Flow do
  @moduledoc """
  Board change notices: `{:board, entity, verb, task_id}` on the local
  PubSub topic `"board"`, and the same change as a ref-only event on
  `continuum.board.<entity>.<verb>`. Call `publish/3` after the rows are
  persisted. Changes: task.created, wave.added, wave.status_changed,
  entry.appended, call.started, call.completed, mirror.imported.
  """

  alias CosmoHost.Continuum.Flow, as: Continuum

  require Logger

  @topic "board"

  @type entity :: :task | :wave | :entry | :call | :mirror
  @type verb ::
          :created | :added | :status_changed | :appended | :started | :completed | :imported

  @doc "Receive the board notices in the calling process."
  @spec subscribe() :: :ok
  def subscribe, do: Phoenix.PubSub.subscribe(CosmoHost.PubSub, @topic)

  @doc """
  Announce a persisted change. A failure is logged here and must not fail
  the write; the returned error is the JetStream publish's.
  """
  @spec publish(entity(), verb(), pos_integer() | nil) :: :ok | {:error, term()}
  def publish(entity, verb, task_id) do
    notify({:board, entity, verb, task_id})
    subject = "continuum.board.#{entity}.#{verb}"

    case publish_event(subject, %{"task_id" => task_id}) do
      {:ok, _seq} ->
        :ok

      {:error, reason} = error ->
        Logger.warning("board flow: publish of #{subject} failed: #{inspect(reason)}")
        error
    end
  end

  # A PubSub that is down raises on its unknown registry.
  defp notify(message) do
    with {:error, reason} <- Phoenix.PubSub.broadcast(CosmoHost.PubSub, @topic, message) do
      Logger.warning("board flow: local notice failed: #{inspect(reason)}")
    end
  rescue
    error in ArgumentError ->
      Logger.warning("board flow: local notice failed: #{Exception.message(error)}")
  end

  # A dead or stuck flow process exits the caller.
  defp publish_event(subject, payload) do
    Continuum.publish_event(subject, payload)
  catch
    :exit, _ -> {:error, :flow_unavailable}
  end
end
