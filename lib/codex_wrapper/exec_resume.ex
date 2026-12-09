defmodule CodexWrapper.ExecResume do
  @moduledoc """
  ExecResume command -- resume an existing session non-interactively.

  Wraps `codex exec resume [session_id] [prompt]` with the full set of CLI flags.

  ## Usage

      config = CodexWrapper.Config.new(working_dir: "/path/to/project")

      # Resume the most recent session
      exec = CodexWrapper.ExecResume.new()
        |> CodexWrapper.ExecResume.last()
        |> CodexWrapper.ExecResume.prompt("continue with tests")

      {:ok, result} = CodexWrapper.ExecResume.execute(exec, config)

      # Resume a specific session by ID
      exec = CodexWrapper.ExecResume.new()
        |> CodexWrapper.ExecResume.session_id("abc-123")
        |> CodexWrapper.ExecResume.prompt("add error handling")

      {:ok, result} = CodexWrapper.ExecResume.execute(exec, config)
  """

  @behaviour CodexWrapper.Command

  alias CodexWrapper.{
    Argv,
    Command,
    Config,
    ConfigFields,
    Connection,
    ExecLevel,
    JsonLineEvent,
    Result,
    Runner,
    Telemetry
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
  @type cyber_access_program :: :standard | :daybreak_blue | :daybreak_red
  @type approval_policy :: :untrusted | :on_request | :never

  @type t :: %__MODULE__{
          session_id: String.t() | nil,
          prompt: String.t() | nil,
          prompt_input: :stdin | :argv,
          last: boolean(),
          all: boolean(),
          model: String.t() | nil,
          sandbox: sandbox_mode() | nil,
          approval_policy: approval_policy() | nil,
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
          cyber_access_program: cyber_access_program() | nil,
          config_fields: %{optional(String.t()) => String.t()},
          strict_config: boolean(),
          ignore_user_config: boolean(),
          ignore_rules: boolean(),
          extra_args: [String.t()]
        }

  defstruct [
    :session_id,
    :prompt,
    :model,
    :output_schema,
    :output_last_message,
    :sandbox,
    :approval_policy,
    :search,
    :thread_source,
    :cyber_access_program,
    last: false,
    all: false,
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
    exec_level: %ExecLevel{},
    config_fields: %{},
    strict_config: false,
    ignore_user_config: false,
    ignore_rules: false,
    extra_args: []
  ]

  # --- Constructor ---

  @doc """
  Create a new exec resume command.
  """
  @spec new() :: t()
  def new, do: %__MODULE__{}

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

  @doc "Set the session ID to resume."
  @spec session_id(t(), String.t()) :: t()
  def session_id(%__MODULE__{} = e, id), do: %{e | session_id: id}

  @doc "Set the continuation prompt."
  @spec prompt(t(), String.t()) :: t()
  def prompt(%__MODULE__{} = e, prompt), do: %{e | prompt: prompt}

  @doc "Resume the most recent session."
  @spec last(t()) :: t()
  def last(%__MODULE__{} = e), do: %{e | last: true}

  @doc "Show all sessions (disables cwd filtering)."
  @spec all(t()) :: t()
  def all(%__MODULE__{} = e), do: %{e | all: true}

  @doc "Set the model."
  @spec model(t(), String.t()) :: t()
  def model(%__MODULE__{} = e, model), do: %{e | model: model}

  @doc """
  Set the sandbox mode.

  Emits `-c sandbox_mode="<mode>"` rather than `--sandbox <mode>`: the
  flag is accepted by `codex exec` only, and `codex exec resume` rejects
  it with `unexpected argument`. The config key is the supported
  equivalent and takes the same three values.
  """
  @spec sandbox(t(), sandbox_mode()) :: t()
  def sandbox(%__MODULE__{} = e, mode), do: %{e | sandbox: mode}

  @doc """
  Set the approval policy.

  One of `:untrusted`, `:on_request`, or `:never`. Emitted as the
  `-c approval_policy="<value>"` config override, as `CodexWrapper.Exec`
  does: `codex exec resume` has no approval flag. `:on_failure` is no
  longer a valid policy; passing it raises.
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

  @doc """
  Enable full-auto mode.

  Deprecated upstream. Emits `-c sandbox_mode="workspace-write"`, the
  config-key form of what the Codex CLI now tells you to use in place of
  `--full-auto`. An explicit `sandbox/2` call is more specific and wins
  over this.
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

  @doc """
  Error out when `config.toml` contains fields this Codex version does not recognize.

  Turns a silently-ignored typo in a config file into a failed run, which
  is usually what a programmatic caller wants.
  """
  @spec strict_config(t()) :: t()
  def strict_config(%__MODULE__{} = e), do: %{e | strict_config: true}

  @doc """
  Do not load `$CODEX_HOME/config.toml`.

  Auth still resolves through `CODEX_HOME`; only the config file is
  skipped. Pair with `config/2` overrides for a run that does not pick up
  the developer's personal settings.
  """
  @spec ignore_user_config(t()) :: t()
  def ignore_user_config(%__MODULE__{} = e), do: %{e | ignore_user_config: true}

  @doc "Do not load user or project execpolicy `.rules` files."
  @spec ignore_rules(t()) :: t()
  def ignore_rules(%__MODULE__{} = e), do: %{e | ignore_rules: true}

  @doc "Skip the git repo check."
  @spec skip_git_repo_check(t()) :: t()
  def skip_git_repo_check(%__MODULE__{} = e), do: %{e | skip_git_repo_check: true}

  @doc "Enable ephemeral mode (no session persistence)."
  @spec ephemeral(t()) :: t()
  def ephemeral(%__MODULE__{} = e), do: %{e | ephemeral: true}

  @doc "Enable JSON output."
  @spec json(t()) :: t()
  def json(%__MODULE__{} = e), do: %{e | json: true}

  @doc "Set the output-last-message path."
  @spec output_last_message(t(), String.t()) :: t()
  def output_last_message(%__MODULE__{} = e, path), do: %{e | output_last_message: path}

  @doc "Set the JSON Schema path for the final response."
  @spec output_schema(t(), String.t()) :: t()
  def output_schema(%__MODULE__{} = e, path), do: %{e | output_schema: path}

  @doc "Add an image path."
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

  @doc """
  Append raw `codex exec resume` arguments, the escape hatch for flags this
  builder does not have yet.

  `args` must be a list of strings; anything else raises `ArgumentError`.
  Each element is one argv element, passed unchanged (no splitting or
  quoting), and calls accumulate in order. The arguments follow every
  generated option and come before the `--` separator and the session id and prompt, so the prompt still travels on stdin or argv as `prompt_input/2`
  selects. A `"--"` element raises `ArgumentError`, because it would turn
  the arguments after it into positionals.

  The wrapper does not check these arguments against the CLI: the caller
  is responsible for their validity and for conflicts with generated
  options, including options that change the output format.
  """
  @spec extra_args(t(), [String.t()]) :: t()
  def extra_args(%__MODULE__{} = e, args) do
    :ok = Argv.check_extra_args!(args)
    %{e | extra_args: e.extra_args ++ args}
  end

  # --- Exec-level options (emitted before `resume`) ---

  @doc """
  Select a config profile (`--profile`).

  Emitted before the subcommand, as `codex exec --profile <name> resume`:
  `codex exec` reads it there and applies it to the subcommand, while
  `codex exec resume` rejects it after the subcommand. The CLI layers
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
  """
  @spec execute(t(), Config.t()) :: {:ok, Result.t()} | {:error, term()}
  def execute(%__MODULE__{} = exec, %Config{} = config) do
    Telemetry.span(
      [:codex_wrapper, :exec],
      Telemetry.exec_metadata(:exec_resume, exec),
      fn ->
        Command.run(__MODULE__, exec, config)
      end
    )
  end

  @doc """
  Execute with optional early session and terminal execution observation. See
  `CodexWrapper.ObservedExecution` for options, ordering and raw-output semantics.
  An empty options list delegates to legacy `execute/2`.
  """
  @spec execute(t(), Config.t(), keyword()) :: {:ok, Result.t()} | {:error, term()}
  def execute(%__MODULE__{} = exec, %Config{} = config, []), do: execute(exec, config)

  def execute(%__MODULE__{} = exec, %Config{} = config, opts) do
    Telemetry.span([:codex_wrapper, :exec], Telemetry.exec_metadata(:exec_resume, exec), fn ->
      CodexWrapper.ObservedExecution.run(__MODULE__, exec, config, opts)
    end)
  end

  @doc """
  Execute the command with `--json` and return a list of parsed `%JsonLineEvent{}`.

  Forces `--json` on the command, runs synchronously, then parses
  each NDJSON line from stdout.
  """
  @spec execute_json(t(), Config.t()) :: {:ok, [JsonLineEvent.t()]} | {:error, term()}
  def execute_json(%__MODULE__{} = exec, %Config{} = config) do
    exec = %{exec | json: true}

    case execute(exec, config) do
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
  Execute the command and return a lazy `Stream` of `%JsonLineEvent{}`.

  Reads NDJSON output line-by-line through the configured
  `CodexWrapper.Runner`. Forces `--json` on the command.
  """
  @spec stream(t(), Config.t()) :: Enumerable.t()
  def stream(%__MODULE__{} = exec, %Config{} = config) do
    exec = %{exec | json: true}

    Telemetry.span_stream(
      [:codex_wrapper, :stream],
      Telemetry.exec_metadata(:exec_resume, exec),
      fn ->
        args = Config.base_args(config) ++ args(exec)

        config
        |> Runner.stream_lines(
          config.binary,
          args,
          Command.stdin_opts(exec, Config.stream_opts(config)),
          config.timeout
        )
        |> JsonLineEvent.parse_stream()
      end
    )
  end

  # --- Command behaviour ---

  @impl Command
  def args(%__MODULE__{} = e) do
    ExecLevel.args("resume", e.exec_level)
    |> add_list("-c", config_overrides(e))
    |> add_list("--enable", e.enabled_features)
    |> add_list("--disable", e.disabled_features)
    |> add_bool("--last", e.last)
    |> add_bool("--all", e.all)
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
    |> add_bool("--json", e.json)
    |> add_opt("--output-schema", e.output_schema)
    |> add_opt("--output-last-message", e.output_last_message)
    |> add_extra_args(e.extra_args)
    |> add_positionals([e.session_id, Command.prompt_arg(e)])
  end

  @impl Command
  def parse_output(stdout, exit_code) do
    result = Result.from_cmd({stdout, exit_code})

    if result.success do
      {:ok, result}
    else
      {:ok, result}
    end
  end

  # --- Arg helpers ---

  defp add_positionals(args, values) do
    case Enum.reject(values, &is_nil/1) do
      [] -> args
      positionals -> args ++ ["--" | positionals]
    end
  end

  # Raw caller argv, last before the positional separator. Re-checked here
  # so a struct built without extra_args/2 is held to the same shape.
  defp add_extra_args(args, []), do: args

  defp add_extra_args(args, extra) do
    :ok = Argv.check_extra_args!(extra)
    args ++ extra
  end

  defp add_opt(args, _flag, nil), do: args
  defp add_opt(args, flag, value), do: args ++ [flag, value]
  defp add_bool(args, _flag, false), do: args
  defp add_bool(args, flag, true), do: args ++ [flag]
  defp add_list(args, _flag, []), do: args
  defp add_list(args, flag, values), do: args ++ Enum.flat_map(values, &[flag, &1])

  # --- Port helpers ---

  # `--sandbox` is an `exec`-only flag: `exec resume` rejects it outright.
  # `sandbox_mode` is the config key the subcommand does accept, so the
  # builder option folds into the `-c` overrides rather than dropping.
  # User-supplied overrides come first, so an explicit `sandbox/2` call
  # wins on a last-wins CLI.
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

  # `--full-auto` is deprecated upstream ("use --sandbox workspace-write"),
  # so translate it instead of emitting it. An explicit sandbox/2 call is
  # the more specific instruction and wins.
  defp effective_sandbox(%__MODULE__{sandbox: nil, full_auto: true}), do: :workspace_write
  defp effective_sandbox(%__MODULE__{sandbox: mode}), do: mode

  defp format_sandbox(nil), do: nil
  defp format_sandbox(:read_only), do: "read-only"
  defp format_sandbox(:workspace_write), do: "workspace-write"
  defp format_sandbox(:danger_full_access), do: "danger-full-access"
end
