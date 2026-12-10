defmodule CodexWrapper.DuplexSession.TurnResult do
  @moduledoc """
  The outcome of one app-server turn, built from `turn/completed`.

    * `:thread_id`, `:turn_id` -- protocol ids
    * `:status` -- `:completed`, `:interrupted`, `:failed`, `:in_progress`,
      or `:unknown` for a status this version does not know
    * `:error` -- the turn's `error` map (string keys), or `nil`
    * `:items` -- completed thread items for the turn, in order: the
      `turn/completed` payload's items when it carries any, otherwise the
      `item/completed` notifications the session saw
    * `:final_response` -- text of the last `agentMessage` item, or `nil`
    * `:turn` -- the raw `turn` map from `turn/completed`
  """

  @type status :: :completed | :interrupted | :failed | :in_progress | :unknown

  @type t :: %__MODULE__{
          thread_id: String.t() | nil,
          turn_id: String.t() | nil,
          status: status(),
          error: map() | nil,
          items: [map()],
          final_response: String.t() | nil,
          turn: map()
        }

  defstruct [
    :thread_id,
    :turn_id,
    :error,
    :final_response,
    status: :unknown,
    items: [],
    turn: %{}
  ]

  @doc false
  @spec build(String.t() | nil, map(), [map()]) :: t()
  def build(thread_id, turn, seen_items) when is_map(turn) do
    items =
      case turn["items"] do
        [_ | _] = items -> items
        _ -> seen_items
      end

    %__MODULE__{
      thread_id: thread_id,
      turn_id: turn["id"],
      status: status(turn["status"]),
      error: turn["error"],
      items: items,
      final_response: final_response(items),
      turn: turn
    }
  end

  defp status("completed"), do: :completed
  defp status("interrupted"), do: :interrupted
  defp status("failed"), do: :failed
  defp status("inProgress"), do: :in_progress
  defp status(_other), do: :unknown

  defp final_response(items) do
    items
    |> Enum.reverse()
    |> Enum.find_value(fn
      %{"type" => "agentMessage", "text" => text} when is_binary(text) -> text
      _ -> nil
    end)
  end
end
