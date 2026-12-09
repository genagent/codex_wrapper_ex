defmodule CodexWrapper.ExecFork do
  @moduledoc """
  ExecFork command -- branch an existing session into a new one, non-interactively.

  Wraps `codex exec fork <SESSION_ID> [PROMPT]`. Forking copies the source
  session's history into a new session and runs the optional prompt there.
  The source session is left as it was and stays resumable under its
  original ID.

  ## Usage

      config = CodexWrapper.Config.new(working_dir: "/path/to/project")

      {:ok, fork} =
        CodexWrapper.ExecFork.new("019a...-source-session-id")
        |> CodexWrapper.ExecFork.prompt("try the other approach")
        |> CodexWrapper.ExecFork.fork(config)

      fork.session_id        # the new session
      fork.source_session_id # the session that was forked, unchanged

  `fork/2` is the call to use when the new session ID matters (it
  usually does). `execute/2`, `execute_json/2`, and `stream/2` behave the
  same way as they do on `CodexWrapper.ExecResume`.

  ## Arguments the CLI accepts

  Verified against codex-cli 0.149.0. `codex exec fork` accepts the
  `codex exec resume` flag set without `--last` and `--all`, plus
  `--output-schema`. It rejects `--sandbox` and `--full-auto`, so
  `sandbox/2` and `full_auto/1` emit the config override
  `-c sandbox_mode="<mode>"` the same way `ExecResume` does.

  `profile/2`, `add_dir/2`, `cd/2`, `oss/1`, `local_provider/2`, `color/2`
  and `approve_for_me/1` are emitted before `fork`
  (`codex exec --profile <name> fork ...`), where `codex exec` reads them
  and applies them to the fork (codex-cli 0.165.0).

  ## CLIs without `exec fork`

  An older CLI parses `fork` as the `codex exec` prompt and rejects the
  session ID as an unexpected argument. `execute/2`, `execute_json/2`, and
  `fork/2` recognize that failure and return
  `{:error, {:unsupported, :exec_fork}}`. `supported?/1` checks ahead of
  time. `stream/2` cannot see the exit status or stderr, so when its
  stream ends without a single line it runs `supported?/1` and raises
  `CodexWrapper.UnsupportedError` during enumeration if the CLI has no
  `exec fork`.
  """

  @behaviour CodexWrapper.Command

  alias CodexWrapper.{
    Command,
    Config,
    ConfigFields,
    Connection,
    ExecLevel,
    JsonLineEvent,
    Result,
    Runner,
    Session,
    Telemetry,
    UnsupportedError
  }

  @type sandbox_mode :: :read_only | :workspace_write | :danger_full_access
  @type reasoning_summary :: :auto | :concise | :detailed | :none
  @type verbosity :: :low | :medium | :high
  @type approvals_reviewer :: :user | :auto_review | :guardian_subagent
  @type rollout_budget :: [
          limit_tokens: pos_integer(),
          reminder_at_remaining_tokens: [pos_integer()],
          sampling_token_weight: number(),
          prefill_token_weight: number()
        ]
  @type color_mode :: :always | :never | :auto
  @type web_search_mode :: :cached | :indexed | :live | :disabled
  @type approval_policy :: :untrusted | :on_request | :never
  @type cyber_access_program :: :standard | :daybreak_blue | :daybreak_red

  @type t :: %__MODULE__{
          session_id: String.t(),
          prompt: String.t() | nil,
          prompt_input: :stdin | :argv,
          model: String.t() | nil,
          sandbox: sandbox_mode() | nil,
          full_auto: boolean(),
          dangerously_bypass_approvals_and_sandbox: boolean(),
          dangerously_bypass_hook_trust: boolean(),
          skip_git_repo_check: boolean(),
          ephemeral: boolean(),
          json: boolean(),
          output_schema: String.t() | nil,
          output_last_message: String.t() | nil,
          images: [String.t()],
          config_overrides: [String.t()],
          enabled_features: [String.t()],
          disabled_features: [String.t()],
          exec_level: struct(),
          search: web_search_mode() | nil,
          thread_source: String.t() | nil,
          approval_policy: approval_policy() | nil,
          cyber_access_program: cyber_access_program() | nil,
          worktree: boolean(),
          config_fields: %{optional(String.t()) => String.t()},
          strict_config: boolean(),
          ignore_user_config: boolean(),
          ignore_rules: boolean()
        }

  @typedoc """
  The outcome of `fork/2`.

  `session_id` is the new session the CLI created; `source_session_id` is
  the ID that was forked, exactly as passed to `new/1`.
  """
  @type fork_result :: %{
          session_id: String.t(),
          source_session_id: String.t(),
          result: Result.t(),
          events: [JsonLineEvent.t()]
        }

  @type error ::
          {:invalid_session_id, term()}
          | {:unsupported, :exec_fork}
          | {:exit, non_neg_integer(), Result.t()}
          | {:missing_session_id, Result.t()}
          | term()

  @enforce_keys [:session_id]
  defstruct [
    :session_id,
    :prompt,
    :model,
    :output_schema,
    :output_last_message,
    :sandbox,
    :search,
    :thread_source,
    :approval_policy,
    :cyber_access_program,
    prompt_input: :stdin,
    full_auto: false,
    dangerously_bypass_approvals_and_sandbox: false,
    dangerously_bypass_hook_trust: false,
    skip_git_repo_check: false,
    ephemeral: false,
    json: false,
    images: [],
    config_overrides: [],
    enabled_features: [],
    disabled_features: [],
    worktree: false,
    exec_level: %ExecLevel{},
    config_fields: %{},
    strict_config: false,
    ignore_user_config: false,
    ignore_rules: false
  ]

  # --- Constructor ---

  @doc """
  Create a fork of the session with the given ID (a UUID or a thread name).

  The ID is checked by `validate/1` when the command runs, not here, so a
  builder can be assembled from untrusted input and rejected with a
  tagged error rather than an exception.
  """
  @spec new(String.t()) :: t()
  def new(session_id), do: %__MODULE__{session_id: session_id}

  # --- Builder functions ---

  @doc """
  Select how the prompt reaches the CLI: `:stdin` (default) or `:argv`.

  Stdin mode passes `-` as the prompt positional and sends the prompt bytes
  through a private temporary file that is unlinked before codex runs.
  Argv mode retains the positional prompt and exposes it in the process table.
  A prompt of exactly `-` is always sent literally through stdin, including
  in argv mode.
  """
  @spec prompt_input(t(), :stdin | :argv) :: t()
  def prompt_input(%__MODULE__{} = command, mode) when mode in [:stdin, :argv],
    do: %{command | prompt_input: mode}

  @doc """
  Set the prompt to send in the new session after forking.

  The prompt is delivered on stdin by default, with `-` after the `--`
  option terminator. `prompt_input/2` selects argv compatibility mode.
  A prompt of exactly `-` is sent as literal text through stdin in either
  mode; it never reads input from the caller's terminal.
  """
  @spec prompt(t(), String.t()) :: t()
  def prompt(%__MODULE__{} = e, prompt), do: %{e | prompt: prompt}

  @doc "Set the model."
  @spec model(t(), String.t()) :: t()
  def model(%__MODULE__{} = e, model), do: %{e | model: model}

  @doc """
  Set the sandbox mode.

  Emits `-c sandbox_mode="<mode>"`: `codex exec fork` rejects `--sandbox`
  with `unexpected argument`, and the config key takes the same three
  values.
  """
  @spec sandbox(t(), sandbox_mode()) :: t()
  def sandbox(%__MODULE__{} = e, mode), do: %{e | sandbox: mode}

  @doc """
  Enable full-auto mode.

  Deprecated upstream, and `codex exec fork` rejects `--full-auto`. Emits
  `-c sandbox_mode="workspace-write"` instead. An explicit `sandbox/2`
  call is more specific and wins over this.
  """
  @spec full_auto(t()) :: t()
  def full_auto(%__MODULE__{} = e), do: %{e | full_auto: true}

  @doc "Bypass all approvals and sandbox. Use with extreme caution."
  @spec dangerously_bypass_approvals_and_sandbox(t()) :: t()
  def dangerously_bypass_approvals_and_sandbox(%__MODULE__{} = e),
    do: %{e | dangerously_bypass_approvals_and_sandbox: true}

  @doc """
  Run enabled hooks without requiring persisted hook trust. Use with extreme caution.

  Hook trust is what stops a repository from running arbitrary commands
  the user never approved. Only appropriate for automation that already
  vets where its hooks come from.
  """
  @spec dangerously_bypass_hook_trust(t()) :: t()
  def dangerously_bypass_hook_trust(%__MODULE__{} = e),
    do: %{e | dangerously_bypass_hook_trust: true}

  @doc "Error out when `config.toml` contains fields this Codex version does not recognize."
  @spec strict_config(t()) :: t()
  def strict_config(%__MODULE__{} = e), do: %{e | strict_config: true}

  @doc "Do not load `$CODEX_HOME/config.toml`. Auth still resolves through `CODEX_HOME`."
  @spec ignore_user_config(t()) :: t()
  def ignore_user_config(%__MODULE__{} = e), do: %{e | ignore_user_config: true}

  @doc "Do not load user or project execpolicy `.rules` files."
  @spec ignore_rules(t()) :: t()
  def ignore_rules(%__MODULE__{} = e), do: %{e | ignore_rules: true}

  @doc "Skip the git repo check."
  @spec skip_git_repo_check(t()) :: t()
  def skip_git_repo_check(%__MODULE__{} = e), do: %{e | skip_git_repo_check: true}

  @doc "Enable ephemeral mode: the new session is not persisted to disk."
  @spec ephemeral(t()) :: t()
  def ephemeral(%__MODULE__{} = e), do: %{e | ephemeral: true}

  @doc "Enable JSON output."
  @spec json(t()) :: t()
  def json(%__MODULE__{} = e), do: %{e | json: true}

  @doc "Set the path of a JSON Schema file describing the final response shape."
  @spec output_schema(t(), String.t()) :: t()
  def output_schema(%__MODULE__{} = e, path), do: %{e | output_schema: path}

  @doc "Set the output-last-message path."
  @spec output_last_message(t(), String.t()) :: t()
  def output_last_message(%__MODULE__{} = e, path), do: %{e | output_last_message: path}

  @doc "Add an image to attach to the prompt sent after forking."
  @spec image(t(), String.t()) :: t()
  def image(%__MODULE__{} = e, path), do: %{e | images: e.images ++ [path]}

  @doc "Add a config override (key=value)."
  @spec config(t(), String.t()) :: t()
  def config(%__MODULE__{} = e, kv), do: %{e | config_overrides: e.config_overrides ++ [kv]}

  @doc "Enable a feature."
  @spec enable(t(), String.t()) :: t()
  def enable(%__MODULE__{} = e, feature),
    do: %{e | enabled_features: e.enabled_features ++ [feature]}

  @doc "Disable a feature."
  @spec disable(t(), String.t()) :: t()
  def disable(%__MODULE__{} = e, feature),
    do: %{e | disabled_features: e.disabled_features ++ [feature]}

  # --- Validation ---

  @doc """
  Check the source session ID before it reaches the CLI.

  Accepts a non-empty string with no leading or trailing whitespace, no
  control characters, and no leading `-` (which the CLI would parse as a
  flag). Both UUIDs and thread names pass. Anything else returns
  `{:error, {:invalid_session_id, value}}`.
  """
  @spec validate(t()) :: :ok | {:error, {:invalid_session_id, term()}}
  def validate(%__MODULE__{session_id: id}) do
    if valid_session_id?(id), do: :ok, else: {:error, {:invalid_session_id, id}}
  end

  defp valid_session_id?(id) when is_binary(id) and id != "" do
    String.trim(id) == id and
      not String.starts_with?(id, "-") and
      String.valid?(id) and
      not String.match?(id, ~r/[[:cntrl:]]/u)
  end

  defp valid_session_id?(_), do: false

  # --- Capability ---

  @doc """
  Return whether the installed CLI has `codex exec fork`.

  Runs `codex exec fork --help`, which needs no authentication and starts
  no session.
  """
  @spec supported?(Config.t()) :: boolean()
  def supported?(%Config{} = config) do
    args = Config.base_args(config) ++ ["exec", "fork", "--help"]

    case Runner.run(config, args) do
      {:ok, {out, 0}} -> String.contains?(out, "exec fork")
      _ -> false
    end
  end

  # --- Exec-level options (emitted before `fork`) ---

  @doc """
  Select a config profile (`--profile`).

  Emitted before the subcommand, as `codex exec --profile <name> fork`:
  `codex exec` reads it there and applies it to the subcommand, while
  `codex exec fork` rejects it after the subcommand. The CLI layers
  `$CODEX_HOME/<name>.config.toml` on top of the base `config.toml`; a
  missing profile file is not an error.
  """
  @spec profile(t(), String.t()) :: t()
  def profile(%__MODULE__{} = e, name) when is_binary(name),
    do: %{e | exec_level: %{e.exec_level | profile: name}}

  @doc """
  Make an additional directory writable (`--add-dir`, before the subcommand).

  This widens the sandbox: codex may write to `dir` as well as the
  workspace. See the README section on git commits.
  """
  @spec add_dir(t(), String.t()) :: t()
  def add_dir(%__MODULE__{} = e, dir) when is_binary(dir),
    do: %{e | exec_level: %{e.exec_level | add_dirs: e.exec_level.add_dirs ++ [dir]}}

  @doc "Set the agent's working root (`--cd`, before the subcommand)."
  @spec cd(t(), String.t()) :: t()
  def cd(%__MODULE__{} = e, dir) when is_binary(dir),
    do: %{e | exec_level: %{e.exec_level | cd: dir}}

  @doc "Use an open-source provider (`--oss`, before the subcommand)."
  @spec oss(t()) :: t()
  def oss(%__MODULE__{} = e), do: %{e | exec_level: %{e.exec_level | oss: true}}

  @doc """
  Select which local provider to use, `"lmstudio"` or `"ollama"`
  (`--local-provider`, before the subcommand).
  """
  @spec local_provider(t(), String.t()) :: t()
  def local_provider(%__MODULE__{} = e, provider) when is_binary(provider),
    do: %{e | exec_level: %{e.exec_level | local_provider: provider}}

  @doc "Set the color mode: `:always`, `:never`, or `:auto` (`--color`, before the subcommand)."
  @spec color(t(), color_mode()) :: t()
  def color(%__MODULE__{} = e, mode) when mode in [:always, :never, :auto],
    do: %{e | exec_level: %{e.exec_level | color: mode}}

  @doc """
  Route approval requests through automatic review (`--approve-for-me`,
  before the subcommand).

  Codex reviews each approval request itself, using the workspace-write
  sandbox.
  """
  @spec approve_for_me(t()) :: t()
  def approve_for_me(%__MODULE__{} = e),
    do: %{e | exec_level: %{e.exec_level | approve_for_me: true}}

  @doc """
  Set the approval policy: `:untrusted`, `:on_request`, or `:never`.

  Emitted as the `-c approval_policy="<value>"` config override, as
  `CodexWrapper.Exec` does. `:on_failure` is no longer a valid policy;
  passing it raises.
  """
  @spec approval_policy(t(), approval_policy()) :: t()
  def approval_policy(%__MODULE__{}, :on_failure) do
    raise ArgumentError, """
    :on_failure is no longer a valid approval policy.

    The Codex CLI dropped it along with the --ask-for-approval flag.
    Valid policies are :untrusted, :on_request, and :never.
    """
  end

  def approval_policy(%__MODULE__{} = e, policy) when policy in [:untrusted, :on_request, :never],
    do: %{e | approval_policy: policy}

  @doc "Enable live web search. Shorthand for `search(e, :live)`."
  @spec search(t()) :: t()
  def search(%__MODULE__{} = e), do: search(e, :live)

  @doc """
  Set the web search mode: `:cached`, `:indexed`, `:live`, or `:disabled`.

  Emitted as the `-c web_search="<mode>"` config override, as
  `CodexWrapper.Exec` does.
  """
  @spec search(t(), web_search_mode()) :: t()
  def search(%__MODULE__{} = e, mode) when mode in [:cached, :indexed, :live, :disabled],
    do: %{e | search: mode}

  @doc """
  Set the source classification for a newly created or forked thread
  (`--thread-source`). Requires codex-cli 0.157.1 or later.
  """
  @spec thread_source(t(), String.t()) :: t()
  def thread_source(%__MODULE__{} = e, source) when is_binary(source),
    do: %{e | thread_source: source}

  @doc """
  Request an experimental cyber access program for this turn
  (`--cyber-access-program`): `:standard`, `:daybreak_blue` or
  `:daybreak_red`.

  OpenAI provider only. Requires codex-cli 0.162.0 or later.
  """
  @spec cyber_access_program(t(), cyber_access_program()) :: t()
  def cyber_access_program(%__MODULE__{} = e, program)
      when program in [:standard, :daybreak_blue, :daybreak_red],
      do: %{e | cyber_access_program: program}

  @doc """
  Run the fork in a new codex-managed git worktree (`--worktree`).

  The CLI rejects it together with `ephemeral/1`; building such a command
  raises `ArgumentError`. `codex exec resume` and `codex exec review`
  reject `--worktree`, so only `ExecFork` has this builder. Requires
  codex-cli 0.157.1 or later.
  """
  @spec worktree(t()) :: t()
  def worktree(%__MODULE__{} = e), do: %{e | worktree: true}

  @doc "Connect to an existing app server (`--remote`). See `CodexWrapper.Exec.remote/2`."
  @spec remote(t(), String.t()) :: t()
  def remote(%__MODULE__{} = e, address) when is_binary(address),
    do: put_in(e.exec_level.connection.remote, address)

  @doc """
  Name the environment variable holding the remote bearer token
  (`--remote-auth-token-env`). See `CodexWrapper.Exec.remote_auth_token_env/2`.
  """
  @spec remote_auth_token_env(t(), String.t()) :: t()
  def remote_auth_token_env(%__MODULE__{} = e, name) do
    :ok = Connection.allowed_env!(name)
    put_in(e.exec_level.connection.remote_auth_token_env, name)
  end

  @doc "Persistently trust this project (`--trust`). See `CodexWrapper.Exec.trust/1`."
  @spec trust(t()) :: t()
  def trust(%__MODULE__{} = e), do: put_in(e.exec_level.connection.trust, true)

  # --- Typed config fields (`-c`) ---

  @doc """
  Set the reasoning effort (`-c model_reasoning_effort="<effort>"`).

  Any non-empty string the model advertises, for example `"low"`,
  `"medium"` or `"high"`. An empty string raises `ArgumentError`.
  """
  @spec reasoning_effort(t(), String.t()) :: t()
  def reasoning_effort(%__MODULE__{} = e, effort), do: put_field(e, :reasoning_effort, effort)

  @doc """
  Set the reasoning summary (`-c model_reasoning_summary="<value>"`):
  `:auto`, `:concise`, `:detailed` or `:none`.
  """
  @spec reasoning_summary(t(), reasoning_summary()) :: t()
  def reasoning_summary(%__MODULE__{} = e, value), do: put_field(e, :reasoning_summary, value)

  @doc "Set the output verbosity (`-c model_verbosity=\"<value>\"`): `:low`, `:medium` or `:high`."
  @spec verbosity(t(), verbosity()) :: t()
  def verbosity(%__MODULE__{} = e, value), do: put_field(e, :verbosity, value)

  @doc """
  Select who reviews approval requests (`-c approvals_reviewer="<value>"`):
  `:user`, `:auto_review` or `:guardian_subagent` (a legacy value).
  """
  @spec approvals_reviewer(t(), approvals_reviewer()) :: t()
  def approvals_reviewer(%__MODULE__{} = e, value),
    do: put_field(e, :approvals_reviewer, value)

  @doc """
  Enable codex's native rollout token budget
  (`-c features.rollout_budget={enabled=true,...}`).

  `:limit_tokens` (a positive integer) and `:reminder_at_remaining_tokens`
  (a non-empty list of positive integers) are required by codex.
  `:sampling_token_weight` and `:prefill_token_weight` are optional
  positive numbers. Anything else raises `ArgumentError`.

      rollout_budget(e, limit_tokens: 100_000, reminder_at_remaining_tokens: [50_000, 10_000])
  """
  @spec rollout_budget(t(), rollout_budget()) :: t()
  def rollout_budget(%__MODULE__{} = e, opts), do: put_field(e, :rollout_budget, opts)

  defp put_field(e, key, value),
    do: %{e | config_fields: ConfigFields.put(e.config_fields, key, value)}

  # --- Execution ---

  @doc """
  Execute the command synchronously, returning a parsed `%Result{}`.

  A non-zero exit is still `{:ok, %Result{success: false}}`, as with
  `ExecResume.execute/2`, except when the CLI has no `exec fork`, which
  returns `{:error, {:unsupported, :exec_fork}}`. An invalid session ID
  returns `{:error, {:invalid_session_id, value}}` without spawning.
  """
  @spec execute(t(), Config.t()) :: {:ok, Result.t()} | {:error, error()}
  def execute(%__MODULE__{} = exec, %Config{} = config) do
    with :ok <- validate(exec) do
      Telemetry.span(
        [:codex_wrapper, :exec],
        Telemetry.exec_metadata(:exec_fork, exec),
        fn ->
          __MODULE__
          |> Command.run(exec, config)
          |> check_supported(exec)
        end
      )
    end
  end

  @doc """
  Execute with optional early session and terminal execution observation. See
  `CodexWrapper.ObservedExecution` for options, ordering and raw-output semantics.
  An empty options list delegates to legacy `execute/2`.
  """
  @spec execute(t(), Config.t(), keyword()) :: {:ok, Result.t()} | {:error, term()}
  def execute(%__MODULE__{} = exec, %Config{} = config, []), do: execute(exec, config)

  def execute(%__MODULE__{} = exec, %Config{} = config, opts) do
    case validate(exec) do
      :ok ->
        Telemetry.span([:codex_wrapper, :exec], Telemetry.exec_metadata(:exec_fork, exec), fn ->
          __MODULE__
          |> CodexWrapper.ObservedExecution.run(exec, config, opts)
          |> check_supported(exec)
        end)

      {:error, _} = error ->
        CodexWrapper.EvidencedExecution.reject(opts, error)
    end
  end

  @doc """
  Execute with `--json` and return the parsed `%JsonLineEvent{}` list.
  """
  @spec execute_json(t(), Config.t()) :: {:ok, [JsonLineEvent.t()]} | {:error, error()}
  def execute_json(%__MODULE__{} = exec, %Config{} = config) do
    case execute(%{exec | json: true}, config) do
      {:ok, result} -> {:ok, JsonLineEvent.parse_lines(result.stdout)}
      {:error, _} = err -> err
    end
  end

  @doc """
  Execute with `--json` and optional session observation, then parse stdout.
  See `execute/3` for execution options.
  """
  @spec execute_json(t(), Config.t(), keyword()) :: {:ok, [JsonLineEvent.t()]} | {:error, term()}
  def execute_json(%__MODULE__{} = exec, %Config{} = config, opts) do
    case execute(%{exec | json: true}, config, opts) do
      {:ok, result} -> {:ok, JsonLineEvent.parse_lines(result.stdout)}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Fork the session and return the new session ID alongside the source.

  Forces `--json`. Returns `{:ok, fork_result()}` when the CLI exits 0
  and reports the new thread ID in its `thread.started` event. The new ID
  comes from the CLI's output, never from the builder, so
  `source_session_id` is always the ID that was forked.

  Errors:

    * `{:invalid_session_id, value}` -- rejected before spawning
    * `{:unsupported, :exec_fork}` -- the installed CLI has no `exec fork`
    * `{:exit, code, result}` -- the CLI exited non-zero (for example, an
      unknown source session: `no rollout found for thread id`)
    * `{:missing_session_id, result}` -- exit 0 without a new thread ID
    * `{:timeout, ms}` and runner errors, as from `execute/2`
  """
  @spec fork(t(), Config.t()) :: {:ok, fork_result()} | {:error, error()}
  def fork(%__MODULE__{} = exec, %Config{} = config) do
    with {:ok, %Result{} = result} <- execute(%{exec | json: true}, config) do
      to_fork_result(result, exec.session_id)
    end
  end

  @doc """
  Fork with optional early observation and retain the existing fork result shape.
  Observed identity is accepted only from valid stdout `thread.started` events.
  See `CodexWrapper.ObservedExecution` for execution options.
  """
  @spec fork(t(), Config.t(), keyword()) :: {:ok, fork_result()} | {:error, error()}
  def fork(%__MODULE__{} = exec, %Config{} = config, []), do: fork(exec, config)

  def fork(%__MODULE__{} = exec, %Config{} = config, opts) do
    with {:ok, %Result{} = result} <- execute(%{exec | json: true}, config, opts) do
      to_fork_result(result, exec.session_id, :observed)
    end
  end

  defp to_fork_result(result, source, mode \\ :legacy)

  defp to_fork_result(%Result{success: false, exit_code: code} = result, _source, _mode),
    do: {:error, {:exit, code, result}}

  defp to_fork_result(%Result{} = result, source, mode) do
    events = JsonLineEvent.parse_lines(result.stdout)

    case fork_session_id(events, mode) do
      id when is_binary(id) and id != "" ->
        {:ok, %{session_id: id, source_session_id: source, result: result, events: events}}

      _ ->
        {:error, {:missing_session_id, result}}
    end
  end

  defp fork_session_id(events, :legacy), do: Session.extract_session_id(events)

  defp fork_session_id(events, :observed) do
    Enum.find_value(events, fn event ->
      case CodexWrapper.SessionObservation.parse(event.raw) do
        nil -> nil
        observation -> observation.session_id
      end
    end)
  end

  @doc """
  Execute the command and return a lazy `Stream` of `%JsonLineEvent{}`.

  Forces `--json`. Raises `ArgumentError` for an invalid session ID,
  since a stream has no error tuple to return. The new session ID is in
  the first `thread.started` event.

  On a CLI without `exec fork`, enumerating the stream raises
  `CodexWrapper.UnsupportedError` with `capability: :exec_fork`, the
  stream counterpart of `{:error, {:unsupported, :exec_fork}}`. Only a
  stream that ends without output pays for the `supported?/1` check; a
  stream that yields a line, or that the consumer halts early, never
  runs it. An empty stream from a CLI that does have `exec fork` (for
  example, an unknown source session) still ends without raising.
  """
  @spec stream(t(), Config.t()) :: Enumerable.t()
  def stream(%__MODULE__{} = exec, %Config{} = config) do
    case validate(exec) do
      :ok ->
        :ok

      {:error, reason} ->
        raise ArgumentError, "invalid exec fork session id: #{inspect(reason)}"
    end

    exec = %{exec | json: true}

    Telemetry.span_stream(
      [:codex_wrapper, :stream],
      Telemetry.exec_metadata(:exec_fork, exec),
      fn ->
        args = Config.base_args(config) ++ args(exec)

        config
        |> Runner.stream_lines(
          config.binary,
          args,
          Command.stdin_opts(exec, Config.stream_opts(config)),
          config.timeout
        )
        |> raise_if_unsupported(config)
        |> JsonLineEvent.parse_stream()
      end
    )
  end

  # An older CLI writes its usage error to stderr, which a stream never
  # sees, so it shows up as a stream with no lines at all. Only that case
  # is worth the extra `exec fork --help` spawn. `last_fun` runs when the
  # producer finishes, not when the consumer halts early.
  defp raise_if_unsupported(lines, config) do
    Stream.transform(
      lines,
      fn -> false end,
      fn line, _seen -> {[line], true} end,
      fn
        true ->
          {[], true}

        false ->
          if supported?(config),
            do: {[], false},
            else: raise(UnsupportedError, capability: :exec_fork)
      end,
      fn _seen -> :ok end
    )
  end

  # An older CLI parses `fork` as the `codex exec` prompt and then trips
  # over the session ID (`unexpected argument '<id>' found`); a CLI that
  # grew subcommand parsing but not `fork` would say so directly.
  defp check_supported({:ok, %Result{success: false, stdout: out, stderr: stderr}} = ok, exec) do
    out = out <> stderr

    if String.contains?(out, "unexpected argument '#{exec.session_id}'") or
         String.contains?(out, "unrecognized subcommand 'fork'") do
      {:error, {:unsupported, :exec_fork}}
    else
      ok
    end
  end

  defp check_supported(other, _exec), do: other

  # --- Command behaviour ---

  @impl Command
  def args(%__MODULE__{} = e) do
    validate_combinations!(e)

    ExecLevel.args("fork", e.exec_level)
    |> add_list("-c", config_overrides(e))
    |> add_list("--enable", e.enabled_features)
    |> add_list("--disable", e.disabled_features)
    |> add_list("--image", e.images)
    |> add_bool("--strict-config", e.strict_config)
    |> add_opt("--model", e.model)
    |> add_bool(
      "--dangerously-bypass-approvals-and-sandbox",
      e.dangerously_bypass_approvals_and_sandbox
    )
    |> add_bool("--dangerously-bypass-hook-trust", e.dangerously_bypass_hook_trust)
    |> add_bool("--skip-git-repo-check", e.skip_git_repo_check)
    |> add_bool("--ephemeral", e.ephemeral)
    |> ExecLevel.subcommand_args(e)
    |> add_bool("--ignore-user-config", e.ignore_user_config)
    |> add_bool("--ignore-rules", e.ignore_rules)
    |> add_opt("--output-schema", e.output_schema)
    |> add_bool("--json", e.json)
    |> add_opt("--output-last-message", e.output_last_message)
    |> add_positionals([e.session_id, Command.prompt_arg(e)])
  end

  @impl Command
  def parse_output(stdout, exit_code), do: {:ok, Result.from_cmd({stdout, exit_code})}

  # --- Arg helpers ---

  # `--` ends option parsing, so a prompt beginning with `-` or `--` reaches
  # the CLI as the prompt instead of being parsed as a flag.
  defp add_positionals(args, values), do: args ++ ["--" | Enum.reject(values, &is_nil/1)]
  defp add_opt(args, _flag, nil), do: args
  defp add_opt(args, flag, value), do: args ++ [flag, value]
  defp add_bool(args, _flag, false), do: args
  defp add_bool(args, flag, true), do: args ++ [flag]
  defp add_list(args, _flag, []), do: args
  defp add_list(args, flag, values), do: args ++ Enum.flat_map(values, &[flag, &1])

  # codex-cli 0.165.0 rejects this at argument parsing. Failing here keeps
  # the error before spawning and names the builder calls.
  defp validate_combinations!(%__MODULE__{worktree: true, ephemeral: true}) do
    raise ArgumentError, "worktree/1 cannot be combined with ephemeral/1"
  end

  defp validate_combinations!(_e), do: :ok

  # `codex exec fork` rejects `--sandbox`; `sandbox_mode` is the config key
  # it accepts. User-supplied overrides come first, so the builder's
  # sandbox wins on a last-wins CLI, matching ExecResume.
  defp config_overrides(%__MODULE__{} = e) do
    e.config_overrides ++
      ConfigFields.overrides(e.config_fields) ++
      ExecLevel.config_overrides(e) ++ sandbox_override(e)
  end

  defp sandbox_override(%__MODULE__{} = e) do
    case format_sandbox(effective_sandbox(e)) do
      nil -> []
      mode -> [~s(sandbox_mode="#{mode}")]
    end
  end

  defp effective_sandbox(%__MODULE__{sandbox: nil, full_auto: true}), do: :workspace_write
  defp effective_sandbox(%__MODULE__{sandbox: mode}), do: mode

  defp format_sandbox(nil), do: nil
  defp format_sandbox(:read_only), do: "read-only"
  defp format_sandbox(:workspace_write), do: "workspace-write"
  defp format_sandbox(:danger_full_access), do: "danger-full-access"
end
