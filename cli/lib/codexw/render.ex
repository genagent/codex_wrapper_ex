defmodule Codexw.Render do
  @moduledoc """
  Render rollout entries for a terminal.

  Takes `{envelope_type, payload}`; `envelope_type` is `nil` for a legacy
  line without codex's envelope. Messages the CLI injects itself (text that
  starts with `<`, such as `<environment_context>`) and `developer`
  messages are skipped.
  """

  @tool_calls ~w(function_call custom_tool_call local_shell_call web_search_call tool_search_call)
  @tool_outputs ~w(function_call_output custom_tool_call_output tool_search_output)

  @doc "Normalize a decoded JSON line or a `CodexWrapper.History` entry."
  @spec normalize(map()) :: {String.t() | nil, map()}
  def normalize(%{type: type, payload: payload}), do: {type, payload}
  def normalize(%{"payload" => payload} = line), do: {line["type"], payload}
  def normalize(%{} = line), do: {nil, line}

  @spec entry({String.t() | nil, term()}, keyword()) :: [String.t()]
  def entry(entry, opts \\ [])

  def entry({type, %{"type" => "message", "role" => role} = p}, _opts)
      when type in ["response_item", nil] and role in ["user", "assistant"] do
    p["content"]
    |> texts()
    |> Enum.reject(&String.starts_with?(String.trim_leading(&1), "<"))
    |> Enum.map(&(label(role) <> " " <> String.trim(&1)))
  end

  def entry({type, %{"type" => call} = p}, opts)
      when type in ["response_item", nil] and call in @tool_calls do
    if opts[:tools],
      do: ["  -> #{p["name"] || call} #{summarize(p["arguments"] || p["input"] || p["action"])}"],
      else: []
  end

  def entry({type, %{"type" => out} = p}, opts)
      when type in ["response_item", nil] and out in @tool_outputs do
    if opts[:tools], do: ["  <- #{summarize(p["output"] || p["tools"])}"], else: []
  end

  def entry({"event_msg", %{"type" => "turn_aborted"} = p}, _opts),
    do: ["-- turn aborted (#{p["reason"] || "unknown"})"]

  def entry({"event_msg", %{"type" => "task_complete", "error" => err}}, _opts)
      when is_binary(err),
      do: ["-- turn failed: #{err}"]

  def entry(_entry, _opts), do: []

  @doc "Whether an entry ends a turn."
  @spec turn_end?({String.t() | nil, term()}) :: boolean()
  def turn_end?({"event_msg", %{"type" => t}}) when t in ["task_complete", "turn_aborted"],
    do: true

  def turn_end?(_), do: false

  @doc "The final answer an entry records, if any."
  @spec answer({String.t() | nil, term()}) :: String.t() | nil
  def answer({"event_msg", %{"type" => "task_complete", "last_agent_message" => m}})
      when is_binary(m),
      do: m

  def answer({type, %{"type" => "message", "role" => "assistant"} = p})
      when type in ["response_item", nil] do
    case texts(p["content"]) do
      [] -> nil
      texts -> Enum.join(texts, "\n")
    end
  end

  def answer(_), do: nil

  defp texts(text) when is_binary(text), do: [text]

  defp texts(parts) when is_list(parts) do
    for %{"type" => t, "text" => text} <- parts,
        t in ["input_text", "output_text", "text"],
        do: text
  end

  defp texts(_), do: []

  defp label("user"), do: IO.iodata_to_binary(IO.ANSI.format([:cyan, "you>"]))
  defp label("assistant"), do: IO.iodata_to_binary(IO.ANSI.format([:green, "codex>"]))

  defp summarize(nil), do: ""

  defp summarize(term) do
    text = if is_binary(term), do: term, else: Jason.encode!(term)
    text = String.replace(text, ~r/\s+/, " ")
    if String.length(text) > 100, do: String.slice(text, 0, 100) <> "...", else: text
  end
end
