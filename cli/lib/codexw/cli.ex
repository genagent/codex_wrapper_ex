defmodule Codexw.CLI do
  @moduledoc "Root command."
  use Cheer.Command

  command "codexw" do
    about "A friendlier command line for driving Codex via codex_wrapper"
    version "0.1.0-dev"
    infer_subcommands true

    option :codex_bin,
      type: :string,
      env: "CODEX_CLI",
      global: true,
      help: "Path to the codex binary (default: PATH lookup)"

    option :codex_home,
      type: :string,
      env: "CODEX_HOME",
      global: true,
      help: "Codex home holding sessions/ (default: ~/.codex)"

    subcommand Codexw.CLI.Exec
    subcommand Codexw.CLI.Last
    subcommand Codexw.CLI.Sessions
    subcommand Codexw.CLI.Version
    subcommand Codexw.CLI.Completion
  end
end
