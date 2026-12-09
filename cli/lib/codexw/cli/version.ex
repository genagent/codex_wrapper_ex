defmodule Codexw.CLI.Version do
  @moduledoc false
  use Cheer.Command

  alias Codexw.Common

  command "version" do
    about "Print the codex CLI version codexw talks to"
  end

  @impl Cheer.Command
  def run(args, _raw) do
    case CodexWrapper.version(Common.config_opts(args)) do
      {:ok, %{version: version}} -> IO.puts(version)
      {:error, reason} -> Common.fail(reason)
    end
  end
end
