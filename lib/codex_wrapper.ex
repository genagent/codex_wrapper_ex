defmodule CodexWrapper do
  @moduledoc """
  Elixir wrapper for the Codex CLI.

  Provides a typed interface for executing commands against the `codex` CLI.

  ## Quick start

      # Simple one-shot exec
      {:ok, result} = CodexWrapper.exec("fix the failing test", working_dir: "/path/to/project")

      # Full control via Exec builder
      config = CodexWrapper.Config.new(working_dir: "/path/to/project")

      CodexWrapper.Exec.new("implement the feature")
      |> CodexWrapper.Exec.model("o3")
      |> CodexWrapper.Exec.sandbox(:danger_full_access)
      |> CodexWrapper.Exec.execute(config)

  ## Binary discovery

  The `codex` binary is found via (in order):
  1. `:binary` option passed directly
  2. `CODEX_CLI` environment variable
  3. System PATH lookup
  """

  alias CodexWrapper.Commands.{Completion, Version}
  alias CodexWrapper.{Config, Exec, ExecResume, JsonLineEvent, Options, Result, Review, Runner}

  @doc """
  Get the Codex CLI version.

  ## Examples

      {:ok, %{version: "codex 0.1.0", raw: "codex 0.1.0"}} = CodexWrapper.version()
  """
  @spec version(keyword()) :: {:ok, %{version: String.t(), raw: String.t()}} | {:error, term()}
  def version(opts \\ []) do
    config = Config.new(opts)
    Version.execute(config)
  end

  @doc """
  Generate a shell completion script.

  ## Examples

      {:ok, script} = CodexWrapper.completion(:zsh)
  """
  @spec completion(Completion.shell(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def completion(shell \\ :bash, opts \\ []) do
    config = Config.new(opts)
    Completion.generate(config, shell)
  end

  @doc """
  Run an arbitrary CLI command that isn't wrapped by a dedicated module.

  This is the escape hatch for new or experimental CLI subcommands.

  Respects the configured `CodexWrapper.Runner` and the `:timeout` option.
  Timeout errors report the runner's effective timeout, which may substitute
  a default when no timeout is supplied. Process cleanup follows the configured
  runner's behavior.

  `:binary` is a literal executable path or name searched on `PATH`, not a
  shell command. Expand `~` and environment variables before passing a path.
  Errors follow the runner: for example, the Port runner reports a missing
  executable as `{:error, {:exit, 127, output}}` from `/bin/sh`.

  ## Examples

      CodexWrapper.raw(["version"])
      CodexWrapper.raw(["exec", "fix the tests"], working_dir: "/tmp")
  """
  @spec raw([String.t()], keyword()) :: {:ok, String.t()} | {:error, term()}
  def raw(args, opts \\ []) when is_list(args) do
    config = Config.new(opts)
    all_args = Config.base_args(config) ++ args

    case Runner.run(config, all_args) do
      {:ok, {output, 0}} -> {:ok, String.trim(output)}
      {:ok, {output, code}} -> {:error, {:exit, code, output}}
      {:error, reason} -> {:error, reason}
    end
  rescue
    e in ErlangError -> {:error, {:system_cmd, e}}
  end

  @doc """
  Execute a prompt non-interactively and return the result.

  Convenience wrapper that builds a `Config` and `Exec` from keyword options.
  Returns `{:ok, %Result{}}` when codex ran, including a nonzero exit:
  `{:ok, %Result{success: false, exit_code: code}}`. Returns `{:error, reason}`
  when it could not be run or timed out. For `--json` output, use
  `CodexWrapper.Turn.from_result/1` to inspect the turn outcome.

  ## Options

  Config options (passed to `CodexWrapper.Config.new/1`):
    * `:runner` / `:runner_options` - Per-config runner and immutable transport
      controls; see `CodexWrapper.Config`
    * `:binary` - Path to codex binary
    * `:working_dir` - Working directory
    * `:env` - Environment variables
    * `:release_env` - Release boot environment policy: `:scrub` (default) or `:inherit`
    * `:timeout` - Timeout in ms
    * `:idle_timeout_ms` - Maximum gap between streaming output frames in ms
    * `:verbose` - Compatibility option: only `false` is supported; `true` raises

  Execution options:
    * `:execution_observer` - `{local_pid, reference}` for one correlated terminal
      `CodexWrapper.ExecutionObservation`; requires an evidenced runner
    * `:session_observer` - `{local_pid, reference}` for an early native thread
      observation. Requires an observed runner; see `CodexWrapper.ObservedExecution`.

  Resume option:
    * `:resume` - Resume an existing thread instead of starting one: a thread id
      (or a thread name codex accepts), or `:last` for the most recent thread
      recorded for the working directory. Runs `codex exec resume` through
      `CodexWrapper.ExecResume`. The exec options below then map as they do for a
      resumed `CodexWrapper.Session` turn: `:worktree` and `:thread_source`
      raise, because `codex exec resume` does not accept them.

  Exec options (passed to `Exec` builder):
    * `:prompt_input` - `:stdin` (default) or `:argv`; see `CodexWrapper.Exec.prompt_input/2`
    * `:model` - Model name
    * `:profile` - Config profile: layers `$CODEX_HOME/<name>.config.toml` (`--profile`)
    * `:sandbox` - `:read_only`, `:workspace_write`, or `:danger_full_access`
    * `:approval_policy` - Approval policy atom (`:untrusted`, `:on_request`, `:never`)
    * `:full_auto` - Deprecated; emits `--sandbox workspace-write` (boolean)
    * `:dangerously_bypass_approvals_and_sandbox` - Bypass all (boolean)
    * `:dangerously_bypass_hook_trust` - Run hooks without persisted trust (boolean)
    * `:strict_config` - Fail on unrecognized `config.toml` keys (boolean)
    * `:ignore_user_config` - Skip `$CODEX_HOME/config.toml` (boolean)
    * `:ignore_rules` - Skip execpolicy `.rules` files (boolean)
    * `:color` - `:always`, `:never`, or `:auto`
    * `:oss` - Use an open-source provider (boolean)
    * `:local_provider` - Local provider name (`"lmstudio"` or `"ollama"`)
    * `:cd` - Working directory for codex subprocess
    * `:skip_git_repo_check` - Skip git check (boolean)
    * `:add_dir` - Directory to make writable (`--add-dir`), or a list of them
    * `:search` - Web search: `true` (live), `false`, or a mode atom
      (`:cached`, `:indexed`, `:live`, `:disabled`)
    * `:ephemeral` - Ephemeral mode (boolean)
    * `:json` - JSON output (boolean)
    * `:output_schema` - Output schema path
    * `:output_last_message` - Output last message path
    * `:image` - Image path, or a list of them
    * `:config` - `key=value` config override, or a list of them
    * `:enable` / `:disable` - Feature name, or a list of them
    * `:approve_for_me` - Route approval requests through automatic review
      (boolean); not with `:sandbox`, `:full_auto` or the bypass flag
    * `:worktree` - Run in a new codex-managed git worktree (boolean); not
      with `:ephemeral`
    * `:thread_source` - Source classification for a new thread
    * `:cyber_access_program` - `:standard`, `:daybreak_blue` or `:daybreak_red`
    * `:extra_args` - Raw argv elements appended after the generated options,
      before the prompt; a list of strings, see `CodexWrapper.Exec.extra_args/2`

  An unknown option, or a value of the wrong type, raises `ArgumentError`.
  A nonzero exit returns `{:ok, %Result{success: false}}`.

  ## Examples

      CodexWrapper.exec("fix the tests")
      CodexWrapper.exec("implement the feature", working_dir: "/path/to/repo", model: "o3")
      CodexWrapper.exec("now add tests", resume: thread_id)
  """
  @spec exec(String.t(), keyword()) :: {:ok, Result.t()} | {:error, term()}
  def exec(prompt, opts \\ []) do
    {config_opts, exec_opts, execution_opts} = split_opts(opts)
    config = Config.new(config_opts)
    {module, command} = exec_command(prompt, exec_opts)
    module.execute(command, config, execution_opts)
  end

  @doc """
  Execute a prompt with `--json` and return parsed NDJSON events.

  See `exec/2` for available options.

  ## Examples

      {:ok, events} = CodexWrapper.exec_json("fix the tests")
      {:ok, events} = CodexWrapper.exec_json("continue", resume: :last)
  """
  @spec exec_json(String.t(), keyword()) :: {:ok, [JsonLineEvent.t()]} | {:error, term()}
  def exec_json(prompt, opts \\ []) do
    {config_opts, exec_opts, execution_opts} = split_opts(opts)
    config = Config.new(config_opts)
    {module, command} = exec_command(prompt, exec_opts)
    module.execute_json(command, config, execution_opts)
  end

  @doc """
  Execute a prompt and return a lazy stream of `%JsonLineEvent{}` values.
  A streaming timeout emits a final `%CodexWrapper.StreamError{}`.

  See `exec/2` for available options, except `:session_observer` (one-shot only).
  `:execution_observer` is also one-shot only and raises `ArgumentError` here.

  With `resume: thread_id` or `resume: :last` the stream comes from
  `codex exec resume`. It yields the same events and ends the same way,
  including the final `%CodexWrapper.StreamError{}` on a timeout or a failed
  start.

  ## Examples

      CodexWrapper.stream("fix the tests")
      |> Enum.each(fn event -> IO.inspect(event.event_type) end)

      CodexWrapper.stream("now add tests", resume: thread_id)
      |> Enum.each(fn event -> IO.inspect(event.event_type) end)
  """
  @spec stream(String.t(), keyword()) :: Enumerable.t()
  def stream(prompt, opts \\ []) do
    {config_opts, exec_opts, execution_opts} = split_opts(opts)

    if Keyword.has_key?(execution_opts, :execution_observer),
      do: raise(ArgumentError, "execution_observer is supported only by one-shot execution")

    config = Config.new(config_opts)
    {module, command} = exec_command(prompt, exec_opts)
    module.stream(command, config)
  end

  @doc """
  Run a code review via `codex exec review`.

  Convenience wrapper that builds a `Config` and `Review` from keyword options.
  Returns `{:ok, %Result{}}` when codex ran, including a nonzero exit:
  `{:ok, %Result{success: false, exit_code: code}}`. Returns `{:error, reason}`
  when it could not be run or timed out. For `--json` output, use
  `CodexWrapper.Turn.from_result/1` to inspect the turn outcome.

  ## Options

  Config options (passed to `CodexWrapper.Config.new/1`):
    * `:runner` / `:runner_options` - Per-config runner and immutable transport
      controls; see `CodexWrapper.Config`
    * `:binary` - Path to codex binary
    * `:working_dir` - Working directory
    * `:env` - Environment variables
    * `:release_env` - Release boot environment policy: `:scrub` (default) or `:inherit`
    * `:timeout` - Timeout in ms
    * `:idle_timeout_ms` - Maximum gap between streaming output frames in ms
    * `:verbose` - Compatibility option: only `false` is supported; `true` raises

  Execution options:
    * `:execution_observer` - `{local_pid, reference}` for one correlated terminal
      `CodexWrapper.ExecutionObservation`; requires an evidenced runner
    * `:session_observer` - `{local_pid, reference}` for an early native thread
      observation. Requires an observed runner; see `CodexWrapper.ObservedExecution`.

  Either observer forces `--json` output.

  Review options (passed to `Review` builder):
    * `:prompt` - Additional review context
    * `:prompt_input` - `:stdin` (default) or `:argv`; a literal `-` always uses stdin
    * `:uncommitted` - Review uncommitted changes (boolean)
    * `:base` - Compare against base branch
    * `:commit` - Review a specific commit
    * `:title` - PR/review title
    * `:model` - Model name
    * `:sandbox` - `:read_only`, `:workspace_write`, or `:danger_full_access`;
      emits `-c sandbox_mode="..."`
    * `:approval_policy` - `:untrusted`, `:on_request`, or `:never`;
      emits `-c approval_policy="..."`
    * `:search` - Web search: `true` (live), `false`, or a mode atom; emits
      `-c web_search="..."`
    * `:profile`, `:cd`, `:add_dir`, `:color`, `:oss`, `:local_provider`,
      `:approve_for_me` - as for `exec/2`, emitted before `review`
    * `:thread_source` - Thread source classification
    * `:full_auto` - Deprecated; emits `-c sandbox_mode="workspace-write"` (boolean)
    * `:dangerously_bypass_approvals_and_sandbox` - Bypass all (boolean)
    * `:dangerously_bypass_hook_trust` - Run hooks without persisted trust (boolean)
    * `:strict_config` - Fail on unrecognized `config.toml` keys (boolean)
    * `:ignore_user_config` - Skip `$CODEX_HOME/config.toml` (boolean)
    * `:ignore_rules` - Skip execpolicy `.rules` files (boolean)
    * `:skip_git_repo_check` - Skip git check (boolean)
    * `:ephemeral` - Ephemeral mode (boolean)
    * `:output_schema` - Output schema path
    * `:json` - JSON output (boolean)
    * `:output_last_message` - Output last message path
    * `:config` - `key=value` config override, or a list of them
    * `:enable` / `:disable` - Feature name, or a list of them

  An unknown option, or a value of the wrong type, raises `ArgumentError`.
  A nonzero exit returns `{:ok, %Result{success: false}}`.

  ## Examples

      CodexWrapper.review(uncommitted: true, working_dir: "/path/to/repo")
      CodexWrapper.review(base: "main", model: "o3")
  """
  @spec review(keyword()) :: {:ok, Result.t()} | {:error, term()}
  def review(opts \\ []) do
    {config_opts, review_opts, execution_opts} = split_opts(opts)
    config = Config.new(config_opts)
    review = Options.review(review_opts)
    Review.execute(review, config, execution_opts)
  end

  # --- Private ---

  @config_keys [
    :runner,
    :runner_options,
    :binary,
    :working_dir,
    :env,
    :release_env,
    :timeout,
    :idle_timeout_ms,
    :verbose
  ]

  # `:resume` picks the builder: a new thread runs `codex exec`, a resumed
  # one `codex exec resume`. Both builders expose the same execute/3,
  # execute_json/3 and stream/2, so callers dispatch on the module.
  defp exec_command(prompt, opts) do
    case Keyword.pop(opts, :resume) do
      {nil, opts} -> {Exec, Options.exec(prompt, opts)}
      {target, opts} -> {ExecResume, Options.resume(target, prompt, opts)}
    end
  end

  defp split_opts(opts) do
    {config_opts, remaining} = Enum.split_with(opts, fn {k, _v} -> k in @config_keys end)

    {execution_opts, command_opts} =
      Keyword.split(remaining, [:session_observer, :execution_observer])

    {config_opts, command_opts, execution_opts}
  end
end
