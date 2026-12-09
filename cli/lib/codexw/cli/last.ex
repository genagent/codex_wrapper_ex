defmodule Codexw.CLI.Last do
  @moduledoc "`codexw last` -- the final answer of a session."
  use Cheer.Command

  alias CodexWrapper.History
  alias Codexw.{Common, Render, Sessions}

  command "last" do
    about "Print the last agent answer of a session (default: latest in this directory)"
    argument :session, type: :string, help: "Thread id, id prefix, or 'latest'"
    option :cwd, type: :string, short: :C, help: "Directory whose sessions 'latest' means"
    option :any_dir, type: :boolean, short: :a, help: "'latest' across all directories"
  end

  @impl Cheer.Command
  def run(args, _raw) do
    here = if args[:any_dir], do: nil, else: Common.cwd(args)

    with {:ok, history} <- Common.history(args),
         {:ok, summary} <- Sessions.resolve(history, args[:session], here),
         {:ok, log} <- History.read_session(history, summary.id),
         text when is_binary(text) <- last_answer(log.entries) do
      IO.puts(text)
    else
      nil -> Common.fail(:no_answer)
      {:error, reason} -> Common.fail(reason)
    end
  end

  defp last_answer(entries) do
    Enum.reduce(entries, nil, fn entry, acc ->
      Render.answer(Render.normalize(entry)) || acc
    end)
  end
end
