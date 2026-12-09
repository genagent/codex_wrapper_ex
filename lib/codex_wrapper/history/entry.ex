defmodule CodexWrapper.History.Entry do
  @moduledoc """
  What a rollout entry means.

  Entries come from `CodexWrapper.History.read_session/2`,
  `CodexWrapper.History.read_from/2`, `CodexWrapper.History.Line.entry/1`
  and the other readers as `t:CodexWrapper.History.entry/0` maps, with the
  payload left as decoded JSON. `record/1` types the ones a caller usually
  wants. The entry keeps its payload as written, for the fields a record
  does not name.

      for entry <- log.entries,
          {:prompt, %{text: text}} <- [CodexWrapper.History.Entry.record(entry)] do
        text
      end

  Same records, fields and rules as the Rust crate's `SessionRecord`,
  except that `:meta` carries the `session_meta` payload map, as
  `CodexWrapper.History.SessionLog` does, rather than a parsed struct.
  """

  alias CodexWrapper.History

  @typedoc "A rollout entry, as `CodexWrapper.History` returns it."
  @type t :: History.entry()

  @typedoc """
  What an entry means. Every field but the ones noted is `nil` when the
  entry does not record it.

    * `{:meta, payload}` - the session's metadata, the first line of a
      session: the `session_meta` payload as written.
    * `{:turn_context, %{turn_id, cwd, model}}` - the settings a turn runs
      with.
    * `{:turn_started, %{turn_id, trigger}}` - a turn began. `trigger`,
      such as `"exec"`, is not recorded by 0.145.0.
    * `{:message, %{role, text, phase}}` - a message in the model's
      context: `role` is `"user"`, `"assistant"` or `"developer"`; `text`
      is the parts' text joined by newlines (`""` without any); `phase`
      is where an assistant message belongs in its turn, such as
      `"final_answer"`, when the model says so. This repeats each
      `:prompt`, and also carries text codex adds by itself with the
      `"user"` role.
    * `{:prompt, %{turn_id, text}}` - a message from the user, without
      images or other attachments. `turn_id` is not recorded in `legacy`
      history mode.
    * `{:tool_call, %{call_id, name, namespace, input}}` - a tool call by
      the model: a function call, custom tool call, `"local_shell"`,
      `"web_search"` or `"tool_search"`. `input` is as written (a function
      call's is a string holding JSON), `nil` when absent. A web search has
      no `call_id`; `namespace` is where the tool comes from, such as an
      MCP server.
    * `{:tool_result, %{call_id, output}}` - the result of a tool call:
      `output` as written, a string or a list of content parts.
    * `{:turn_complete, %{turn_id, last_agent_message, error}}` - a turn
      ended by itself; `error` is why it failed, if it did.
    * `{:turn_aborted, %{turn_id, reason}}` - a turn was interrupted, for
      a `reason` such as `"interrupted"`.

  `role`, `text` and `name` are always strings.
  """
  @type session_record ::
          {:meta, map()}
          | {:turn_context,
             %{turn_id: String.t() | nil, cwd: String.t() | nil, model: String.t() | nil}}
          | {:turn_started, %{turn_id: String.t() | nil, trigger: String.t() | nil}}
          | {:message, %{role: String.t(), text: String.t(), phase: String.t() | nil}}
          | {:prompt, %{turn_id: String.t() | nil, text: String.t()}}
          | {:tool_call,
             %{
               call_id: String.t() | nil,
               name: String.t(),
               namespace: String.t() | nil,
               input: term()
             }}
          | {:tool_result, %{call_id: String.t() | nil, output: term()}}
          | {:turn_complete,
             %{
               turn_id: String.t() | nil,
               last_agent_message: String.t() | nil,
               error: String.t() | nil
             }}
          | {:turn_aborted, %{turn_id: String.t() | nil, reason: String.t() | nil}}

  @doc """
  What `entry` means, or `nil` for one this module does not type.

  Always `nil` for a line without codex's envelope (`type: nil`). See
  `t:session_record/0` for the records.

  A prompt is recorded twice: as a `user_message` or paginated
  `item_completed` event, which is a `:prompt`, and as a `response_item`
  message with the `"user"` role, which is a `:message`. Codex also writes
  context it adds by itself as `"user"` messages, so look for `:prompt` to
  find what the user typed.

      iex> CodexWrapper.History.Entry.record(%{
      ...>   timestamp: nil,
      ...>   type: "event_msg",
      ...>   payload: %{"type" => "user_message", "message" => "hi"},
      ...>   ordinal: nil
      ...> })
      {:prompt, %{turn_id: nil, text: "hi"}}
  """
  @spec record(t()) :: session_record() | nil
  def record(%{type: type, payload: payload}) when is_binary(type),
    do: record(type, payload_type(payload), payload)

  def record(%{}), do: nil

  defp record("session_meta", _, payload) when is_map(payload), do: {:meta, payload}
  defp record("session_meta", _, _payload), do: {:meta, %{}}

  defp record("turn_context", _, payload) do
    {:turn_context,
     %{
       turn_id: string(payload, "turn_id"),
       cwd: string(payload, "cwd"),
       model: string(payload, "model")
     }}
  end

  defp record("event_msg", "task_started", payload) do
    trigger =
      case field(payload, "turn_attribution") do
        attribution when is_map(attribution) -> string(attribution, "turn_trigger")
        _ -> nil
      end

    {:turn_started, %{turn_id: string(payload, "turn_id"), trigger: trigger}}
  end

  # A prompt is also written as a `response_item` message with the user
  # role, but so is the context codex adds by itself.
  defp record("event_msg", "user_message", payload) do
    case string(payload, "message") do
      nil -> nil
      text -> {:prompt, %{turn_id: nil, text: text}}
    end
  end

  defp record("event_msg", "item_completed", payload) do
    case field(payload, "item") do
      %{"type" => "UserMessage", "content" => parts} when is_list(parts) ->
        {:prompt, %{turn_id: string(payload, "turn_id"), text: Enum.join(texts(parts))}}

      _ ->
        nil
    end
  end

  defp record("event_msg", "task_complete", payload) do
    error =
      case field(payload, "error") do
        error when is_map(error) -> string(error, "message")
        _ -> nil
      end

    {:turn_complete,
     %{
       turn_id: string(payload, "turn_id"),
       last_agent_message: string(payload, "last_agent_message"),
       error: error
     }}
  end

  defp record("event_msg", "turn_aborted", payload),
    do: {:turn_aborted, %{turn_id: string(payload, "turn_id"), reason: string(payload, "reason")}}

  defp record("response_item", "message", payload) do
    case string(payload, "role") do
      nil ->
        nil

      role ->
        parts =
          case field(payload, "content") do
            parts when is_list(parts) -> parts
            _ -> []
          end

        {:message,
         %{role: role, text: Enum.join(texts(parts), "\n"), phase: string(payload, "phase")}}
    end
  end

  defp record("response_item", "function_call", payload),
    do: named_call(payload, "arguments")

  defp record("response_item", "custom_tool_call", payload), do: named_call(payload, "input")

  defp record("response_item", "tool_search_call", payload),
    do: call(payload, "tool_search", "arguments")

  defp record("response_item", "web_search_call", payload),
    do: call(payload, "web_search", "action")

  # The fields are those in codex's source. The id of older calls is in `id`.
  defp record("response_item", "local_shell_call", payload) do
    {:tool_call,
     %{
       call_id: string(payload, "call_id") || string(payload, "id"),
       name: "local_shell",
       namespace: nil,
       input: field(payload, "action")
     }}
  end

  defp record("response_item", type, payload)
       when type in ["function_call_output", "custom_tool_call_output"],
       do: result(payload, "output")

  defp record("response_item", "tool_search_output", payload), do: result(payload, "tools")

  defp record(_type, _payload_type, _payload), do: nil

  defp named_call(payload, input) do
    case string(payload, "name") do
      nil -> nil
      name -> call(payload, name, input)
    end
  end

  defp call(payload, name, input) do
    {:tool_call,
     %{
       call_id: string(payload, "call_id"),
       name: name,
       namespace: string(payload, "namespace"),
       input: field(payload, input)
     }}
  end

  # The output key has to be present, though its value may be null.
  defp result(payload, key) when is_map(payload) do
    case Map.fetch(payload, key) do
      {:ok, output} -> {:tool_result, %{call_id: string(payload, "call_id"), output: output}}
      :error -> nil
    end
  end

  defp result(_payload, _key), do: nil

  defp payload_type(payload), do: string(payload, "type")

  defp texts(parts) do
    for %{"text" => text} when is_binary(text) <- parts, do: text
  end

  defp field(payload, key) when is_map(payload), do: Map.get(payload, key)
  defp field(_payload, _key), do: nil

  defp string(payload, key) do
    case field(payload, key) do
      value when is_binary(value) -> value
      _ -> nil
    end
  end
end
