defmodule Codexw.CLI.Exec do
  @moduledoc "`codexw exec` -- one prompt, answer printed as items complete."
  use Cheer.Command

  alias CodexWrapper.{Config, ExecResume, JsonLineEvent, StreamError}
  alias Codexw.{Common, Sessions}

  command "exec" do
    about "Run a prompt with codex exec and print the answer"
    aliases ["e", "ask"]

    trailing_var_arg :prompt, help: "Prompt text; '-' or nothing reads stdin"

    option :model, type: :string, short: :m, help: "Model name"
    option :resume, type: :string, short: :r, help: "Resume a session: id, id prefix, or 'latest'"
    option :cwd, type: :string, short: :C, help: "Working directory for codex"

    option :sandbox,
      type: :string,
      short: :s,
      choices: ~w(read_only workspace_write danger_full_access),
      help: "Sandbox mode"

    option :approval,
      type: :string,
      choices: ~w(untrusted on_request never),
      help: "Approval policy"

    option :skip_git_repo_check, type: :boolean, help: "Run outside a git repository"
    option :tools, type: :boolean, short: :t, help: "Show commands, file changes, and tool calls"
    option :json, type: :boolean, help: "Print codex's JSON events, one per line"
    option :quiet, type: :boolean, short: :q, help: "Omit the thread/usage footer on stderr"
  end

  @impl Cheer.Command
  def run(args, _raw) do
    with {:ok, prompt} <- prompt(args),
         {:ok, events} <- events(prompt, args) do
      events
      |> Enum.reduce(
        %{thread: nil, usage: nil, error: nil, done?: false},
        &on_event(&1, &2, args)
      )
      |> finish(args)
    else
      {:error, reason} -> Common.fail(reason)
    end
  end

  defp prompt(args) do
    case args[:prompt] || [] do
      words when words in [[], ["-"]] -> stdin_prompt()
      words -> {:ok, Enum.join(words, " ")}
    end
  end

  defp stdin_prompt do
    case IO.read(:stdio, :eof) do
      data when is_binary(data) and data != "" -> {:ok, String.trim(data)}
      _ -> {:error, "no prompt given (pass text or pipe it on stdin)"}
    end
  end

  defp events(prompt, %{resume: ref} = args) when is_binary(ref) do
    with {:ok, history} <- Common.history(args),
         {:ok, summary} <- Sessions.resolve(history, ref, Common.cwd(args)) do
      # No public keyword-option entry point for a streamed resume, so build
      # the ExecResume command directly.
      exec =
        ExecResume.new()
        |> ExecResume.session_id(summary.id)
        |> ExecResume.prompt(prompt)
        |> maybe(args[:model], &ExecResume.model(&1, &2))
        |> maybe(atom(args[:sandbox]), &ExecResume.sandbox(&1, &2))
        |> maybe(atom(args[:approval]), &ExecResume.approval_policy(&1, &2))
        |> maybe(args[:cwd] && Path.expand(args[:cwd]), &ExecResume.cd(&1, &2))
        |> maybe(args[:skip_git_repo_check] || nil, fn e, _ ->
          ExecResume.skip_git_repo_check(e)
        end)

      {:ok, ExecResume.stream(exec, Config.new(Common.config_opts(args)))}
    end
  end

  defp events(prompt, args) do
    opts =
      [
        model: args[:model],
        sandbox: atom(args[:sandbox]),
        approval_policy: atom(args[:approval]),
        cd: args[:cwd] && Path.expand(args[:cwd]),
        skip_git_repo_check: args[:skip_git_repo_check]
      ]
      |> Enum.reject(fn {_k, v} -> v in [nil, false] end)

    {:ok, CodexWrapper.stream(prompt, Common.config_opts(args) ++ opts)}
  end

  defp maybe(exec, nil, _fun), do: exec
  defp maybe(exec, value, fun), do: fun.(exec, value)

  # Values come from fixed `choices:` lists, so the atoms already exist.
  defp atom(nil), do: nil
  defp atom(value), do: String.to_existing_atom(value)

  # --- events ---

  # Keep the turn's own error over the exit status reported after it.
  defp on_event(%StreamError{reason: reason}, state, _args),
    do: %{state | error: state.error || "stream ended: #{inspect(reason)}"}

  defp on_event(%JsonLineEvent{data: data} = e, state, %{json: true} = args) do
    IO.puts(Jason.encode!(data))
    track(e, state, args)
  end

  defp on_event(%JsonLineEvent{} = e, state, args) do
    print(e, args)
    track(e, state, args)
  end

  defp track(%JsonLineEvent{event_type: "thread.started", data: d}, state, _),
    do: %{state | thread: d["thread_id"]}

  defp track(%JsonLineEvent{event_type: "turn.completed", data: d}, state, _),
    do: %{state | usage: d["usage"], done?: true}

  defp track(%JsonLineEvent{event_type: "turn.failed", data: d}, state, _),
    do: %{state | error: get_in(d, ["error", "message"]) || "turn failed", done?: true}

  defp track(%JsonLineEvent{event_type: "error", data: d}, state, _),
    do: %{state | error: d["message"] || "codex error"}

  defp track(_e, state, _args), do: state

  defp print(%JsonLineEvent{event_type: "item.completed", data: %{"item" => item}}, args),
    do: print_item(item, args)

  defp print(_e, _args), do: :ok

  defp print_item(%{"type" => "agent_message", "text" => text}, _args), do: IO.puts(text)

  defp print_item(%{"type" => "command_execution"} = item, %{tools: true}),
    do: IO.puts(:stderr, "  $ #{item["command"]} (exit #{item["exit_code"]})")

  defp print_item(%{"type" => "file_change", "changes" => changes}, %{tools: true}) do
    paths = Enum.map_join(changes || [], ", ", &"#{&1["kind"]} #{&1["path"]}")
    IO.puts(:stderr, "  ~ #{paths}")
  end

  defp print_item(%{"type" => "mcp_tool_call"} = item, %{tools: true}),
    do: IO.puts(:stderr, "  -> #{item["server"]}.#{item["tool"]}")

  defp print_item(_item, _args), do: :ok

  # --- end ---

  defp finish(%{error: error}, _args) when is_binary(error), do: Common.fail(error)

  defp finish(%{done?: false}, _args), do: Common.fail("codex ended without completing the turn")

  defp finish(state, args) do
    unless args[:quiet] || args[:json], do: footer(state)
    :ok
  end

  defp footer(%{thread: thread, usage: usage}) do
    parts =
      [
        thread && "thread #{thread}",
        usage && "#{usage["input_tokens"]} in / #{usage["output_tokens"]} out tokens"
      ]
      |> Enum.reject(&is_nil/1)

    if parts != [], do: IO.puts(:stderr, IO.ANSI.format([:faint, Enum.join(parts, " · ")]))
  end
end
