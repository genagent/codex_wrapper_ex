defmodule Codexw.CLI.Sessions do
  @moduledoc "`codexw sessions` -- inspect codex's session rollouts."
  use Cheer.Command

  command "sessions" do
    about "List, show, and follow codex sessions"
    aliases ["s"]
    infer_subcommands true

    subcommand Codexw.CLI.Sessions.List
    subcommand Codexw.CLI.Sessions.Show
    subcommand Codexw.CLI.Sessions.Follow
    subcommand Codexw.CLI.Sessions.Path
  end
end

defmodule Codexw.CLI.Sessions.List do
  @moduledoc false
  use Cheer.Command

  alias CodexWrapper.History
  alias Codexw.{Common, Sessions}

  command "list" do
    about "List recent sessions, newest first"
    aliases ["ls"]
    option :here, type: :boolean, short: :H, help: "Only sessions started in this directory"
    option :cwd, type: :string, short: :C, help: "Directory for --here"
    option :archived, type: :boolean, help: "Include archived sessions"
    option :limit, type: :integer, short: :n, default: 20, help: "Maximum sessions"
    option :json, type: :boolean, help: "Print JSON"
  end

  @impl Cheer.Command
  def run(args, _raw) do
    archived = if args[:archived], do: :all, else: false
    # --here filters after reading each rollout's metadata, so list more.
    limit = if args[:here], do: args[:limit] * 10, else: args[:limit]

    with {:ok, history} <- Common.history(args),
         {:ok, sessions} <- History.list_sessions(history, archived: archived, limit: limit) do
      sessions
      |> Enum.map(&{&1, Sessions.cwd(&1)})
      |> Enum.filter(fn {_s, cwd} -> !args[:here] or cwd == Common.cwd(args) end)
      |> Enum.take(args[:limit])
      |> print(args)
    else
      {:error, reason} -> Common.fail(reason)
    end
  end

  defp print(rows, %{json: true}) do
    Common.print_json(
      Enum.map(rows, fn {s, cwd} -> s |> Map.from_struct() |> Map.put(:cwd, cwd) end)
    )
  end

  defp print(rows, _args) do
    Enum.each(rows, fn {s, cwd} ->
      started =
        if s.started_at,
          do: NaiveDateTime.to_string(s.started_at) |> String.slice(0, 16),
          else: ""

      flags = if s.compressed?, do: "z", else: " "
      IO.puts(Enum.join([String.slice(s.id, 0, 8), started, flags, cwd || ""], "  "))
    end)
  end
end

defmodule Codexw.CLI.Sessions.Show do
  @moduledoc false
  use Cheer.Command

  alias CodexWrapper.History
  alias Codexw.{Common, Render, Sessions}

  command "show" do
    about "Print a session transcript"
    aliases ["cat"]
    argument :session, type: :string, help: "Thread id, id prefix, or 'latest' (default)"
    option :cwd, type: :string, short: :C, help: "Directory whose sessions 'latest' means"
    option :any_dir, type: :boolean, short: :a, help: "'latest' across all directories"
    option :tools, type: :boolean, short: :t, help: "Include tool calls and outputs"
    option :raw, type: :boolean, help: "Print entries as JSON lines"
  end

  @impl Cheer.Command
  def run(args, _raw) do
    here = if args[:any_dir], do: nil, else: Common.cwd(args)

    with {:ok, history} <- Common.history(args),
         {:ok, summary} <- Sessions.resolve(history, args[:session], here),
         {:ok, log} <- History.read_session(history, summary.id) do
      Enum.each(log.entries, &print(&1, args))
    else
      {:error, reason} -> Common.fail(reason)
    end
  end

  defp print(entry, %{raw: true}), do: IO.puts(Jason.encode!(entry))

  defp print(entry, args) do
    entry |> Render.normalize() |> Render.entry(tools: args[:tools]) |> Enum.each(&IO.puts/1)
  end
end

defmodule Codexw.CLI.Sessions.Follow do
  @moduledoc false
  use Cheer.Command

  alias Codexw.{Common, Follow, Render, Sessions}

  command "follow" do
    about "Print a session's new entries as codex writes them"
    aliases ["tail"]
    argument :session, type: :string, help: "Thread id, id prefix, or 'latest' (default)"
    option :cwd, type: :string, short: :C, help: "Directory whose sessions 'latest' means"
    option :any_dir, type: :boolean, short: :a, help: "'latest' across all directories"
    option :from_start, type: :boolean, help: "Start at the beginning instead of the end"
    option :tools, type: :boolean, short: :t, help: "Include tool calls and outputs"
    option :json, type: :boolean, help: "Print each new line as JSON"
    option :until_turn_end, type: :boolean, help: "Exit when a turn completes or aborts"
    option :idle_timeout, type: :integer, help: "Exit after this many seconds without new entries"
    option :interval, type: :integer, default: 500, help: "Poll interval in ms"
  end

  @impl Cheer.Command
  def run(args, _raw) do
    here = if args[:any_dir], do: nil, else: Common.cwd(args)

    with {:ok, history} <- Common.history(args),
         {:ok, summary} <- Sessions.resolve(history, args[:session], here),
         :ok <- Follow.run(summary.path, follow_opts(args)) do
      :ok
    else
      {:error, reason} -> Common.fail(reason)
    end
  end

  defp follow_opts(args) do
    [
      from_start: args[:from_start] == true,
      interval_ms: args[:interval],
      until_turn_end: args[:until_turn_end] == true,
      max_idle_ms: args[:idle_timeout] && args[:idle_timeout] * 1000,
      on_record: printer(args)
    ]
  end

  defp printer(%{json: true}), do: &IO.puts(Jason.encode!(Follow.to_map(&1)))

  defp printer(args) do
    fn line ->
      line |> Render.normalize() |> Render.entry(tools: args[:tools]) |> Enum.each(&IO.puts/1)
    end
  end
end

defmodule Codexw.CLI.Sessions.Path do
  @moduledoc false
  use Cheer.Command

  alias Codexw.{Common, Sessions}

  command "path" do
    about "Print the rollout file path of a session"
    argument :session, type: :string, help: "Thread id, id prefix, or 'latest' (default)"
    option :cwd, type: :string, short: :C, help: "Directory whose sessions 'latest' means"
    option :any_dir, type: :boolean, short: :a, help: "'latest' across all directories"
  end

  @impl Cheer.Command
  def run(args, _raw) do
    here = if args[:any_dir], do: nil, else: Common.cwd(args)

    with {:ok, history} <- Common.history(args),
         {:ok, summary} <- Sessions.resolve(history, args[:session], here) do
      IO.puts(summary.path)
    else
      {:error, reason} -> Common.fail(reason)
    end
  end
end
