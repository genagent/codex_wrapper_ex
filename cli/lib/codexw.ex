defmodule Codexw do
  @moduledoc """
  Escript entry point for `codexw`, a command-line front end for
  `CodexWrapper`.

  Exit codes: `0` success, `1` the command failed, `2` usage error.
  """

  @doc "Escript entry point. Halts the VM."
  @spec main([String.t()]) :: no_return()
  def main(argv) do
    argv |> run() |> exit_code() |> System.halt()
  rescue
    # stdout closed early, e.g. `| head`: stop quietly like other CLIs.
    e in ErlangError ->
      if e.original == :terminated, do: System.halt(0), else: reraise(e, __STACKTRACE__)
  end

  @doc "Dispatch argv without halting."
  @spec run([String.t()]) :: term()
  def run(argv), do: Cheer.run(Codexw.CLI, argv, prog: "codexw")

  @doc "Map a command result to an exit code."
  @spec exit_code(term()) :: 0 | 1 | 2
  def exit_code({:error, :usage}), do: 2
  def exit_code({:error, %Cheer.UsageError{}}), do: 2
  def exit_code({:error, _}), do: 1
  def exit_code(_), do: 0
end
