defmodule CodexWrapper.Review do
  @moduledoc """
  Review command -- code review with git integration.

  Wraps `codex exec review` with review-specific CLI flags.

  ## Usage

      config = CodexWrapper.Config.new(working_dir: "/path/to/repo")

      # Review uncommitted changes
      review = CodexWrapper.Review.new()
        |> CodexWrapper.Review.uncommitted()
        |> CodexWrapper.Review.model("o3")

      {:ok, result} = CodexWrapper.Review.execute(review, config)

      # Review against a base branch
      CodexWrapper.Review.new()
      |> CodexWrapper.Review.base("main")
      |> CodexWrapper.Review.execute(config)

      # Review a specific commit
      CodexWrapper.Review.new()
      |> CodexWrapper.Review.commit("abc123")
      |> CodexWrapper.Review.execute(config)

      # Ask for structured review output
      CodexWrapper.Review.new()
      |> CodexWrapper.Review.uncommitted()
      |> CodexWrapper.Review.output_schema("/path/to/schema.json")
      |> CodexWrapper.Review.execute(config)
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
  @type approval_policy :: :untrusted | :on_request | :never

  @type t :: %__MODULE__{
          prompt: String.t() | nil,
          prompt_input: :stdin | :argv,
          uncommitted: boolean(),
          base: String.t() | nil,
          commit: String.t() | nil,
          title: String.t() | nil,
          model: String.t() | nil,
          sandbox: sandbox_mode() | nil,
          full_auto: boolean(),
          dangerously_bypass_approvals_and_sandbox: boolean(),
          dangerously_bypass_hook_trust: boolean(),
          skip_git_repo_check: boolean(),
          ephemeral: boolean(),
          output_schema: String.t() | nil,
          json: boolean(),
          output_last_message: String.t() | nil,
          config_overrides: [String.t()],
          enabled_features: [String.t()],
          disabled_features: [String.t()],
          exec_level: struct(),
          search: web_search_mode() | nil,
          thread_source: String.t() | nil,
          approval_policy: approval_policy() | nil,
          config_fields: %{optional(String.t()) => String.t()},
          strict_config: boolean(),
          ignore_user_config: boolean(),
          ignore_rules: boolean()
        }

  defstruct [
    :prompt,
    :base,
    :commit,
    :title,
    :model,
    :output_schema,
    :output_last_message,
    :sandbox,
    :search,
    :thread_source,
    :approval_policy,
    uncommitted: false,
    prompt_input: :stdin,
    full_auto: false,
    dangerously_bypass_approvals_and_sandbox: false,
    dangerously_bypass_hook_trust: false,
    skip_git_repo_check: false,
    ephemeral: false,
    json: false,
    config_overrides: [],
    enabled_features: [],
    disabled_features: [],
    exec_level: %ExecLevel{},
    config_fields: %{},
    strict_config: false,
    ignore_user_config: false,
    ignore_rules: false
  ]

  # --- Constructor ---

  @doc """
  Create a new review command.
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

  @doc "Set an optional prompt for additional review context."
  @spec prompt(t(), String.t()) :: t()
  def prompt(%__MODULE__{} = r, prompt), do: %{r | prompt: prompt}

  @doc "Review uncommitted changes."
  @spec uncommitted(t()) :: t()
  def uncommitted(%__MODULE__{} = r), do: %{r | uncommitted: true}

  @doc "Compare against a base branch."
  @spec base(t(), String.t()) :: t()
  def base(%__MODULE__{} = r, branch), do: %{r | base: branch}

  @doc "Review a specific commit."
  @spec commit(t(), String.t()) :: t()
  def commit(%__MODULE__{} = r, sha), do: %{r | commit: sha}

  @doc "Set the PR/review title."
  @spec title(t(), String.t()) :: t()
  def title(%__MODULE__{} = r, title), do: %{r | title: title}

  @doc "Set the model."
  @spec model(t(), String.t()) :: t()
  def model(%__MODULE__{} = r, model), do: %{r | model: model}

  @doc """
  Set the sandbox mode.

  Emits `-c sandbox_mode="<mode>"` rather than `--sandbox <mode>`: the
  flag is accepted by `codex exec` only, and `codex exec review` rejects
  it with `unexpected argument`. The config key is the supported
  equivalent and takes the same three values.
  """
  @spec sandbox(t(), sandbox_mode()) :: t()
  def sandbox(%__MODULE__{} = r, mode), do: %{r | sandbox: mode}

  @doc """
  Enable full-auto mode.

  Deprecated upstream. Emits `-c sandbox_mode="workspace-write"`, the
  config-key form of what the Codex CLI now tells you to use in place of
  `--full-auto`. An explicit `sandbox/2` call is more specific and wins
  over this.
  """
  @spec full_auto(t()) :: t()
  def full_auto(%__MODULE__{} = r), do: %{r | full_auto: true}

  @doc "Bypass all approvals and sandbox. Use with extreme caution."
  @spec dangerously_bypass_approvals_and_sandbox(t()) :: t()
  def dangerously_bypass_approvals_and_sandbox(%__MODULE__{} = r),
    do: %{r | dangerously_bypass_approvals_and_sandbox: true}

  @doc """
  Run enabled hooks without requiring persisted hook trust. Use with extreme caution.

  Hook trust is what stops a repository from running arbitrary commands
  the user never approved. Only appropriate for automation that already
  vets where its hooks come from.
  """
  @spec dangerously_bypass_hook_trust(t()) :: t()
  def dangerously_bypass_hook_trust(%__MODULE__{} = r),
    do: %{r | dangerously_bypass_hook_trust: true}

  @doc """
  Error out when `config.toml` contains fields this Codex version does not recognize.

  Turns a silently-ignored typo in a config file into a failed run, which
  is usually what a programmatic caller wants.
  """
  @spec strict_config(t()) :: t()
  def strict_config(%__MODULE__{} = r), do: %{r | strict_config: true}

  @doc """
  Do not load `$CODEX_HOME/config.toml`.

  Auth still resolves through `CODEX_HOME`; only the config file is
  skipped. Pair with `config/2` overrides for a run that does not pick up
  the developer's personal settings.
  """
  @spec ignore_user_config(t()) :: t()
  def ignore_user_config(%__MODULE__{} = r), do: %{r | ignore_user_config: true}

  @doc "Do not load user or project execpolicy `.rules` files."
  @spec ignore_rules(t()) :: t()
  def ignore_rules(%__MODULE__{} = r), do: %{r | ignore_rules: true}

  @doc "Skip the git repo check."
  @spec skip_git_repo_check(t()) :: t()
  def skip_git_repo_check(%__MODULE__{} = r), do: %{r | skip_git_repo_check: true}

  @doc "Enable ephemeral mode (no session persistence)."
  @spec ephemeral(t()) :: t()
  def ephemeral(%__MODULE__{} = r), do: %{r | ephemeral: true}

  @doc "Set the output schema path."
  @spec output_schema(t(), String.t()) :: t()
  def output_schema(%__MODULE__{} = r, path), do: %{r | output_schema: path}

  @doc "Enable JSON output."
  @spec json(t()) :: t()
  def json(%__MODULE__{} = r), do: %{r | json: true}

  @doc "Set the output-last-message path."
  @spec output_last_message(t(), String.t()) :: t()
  def output_last_message(%__MODULE__{} = r, path), do: %{r | output_last_message: path}

  @doc "Add a config override (key=value)."
  @spec config(t(), String.t()) :: t()
  def config(%__MODULE__{} = r, kv), do: %{r | config_overrides: r.config_overrides ++ [kv]}

  @doc "Enable a feature."
  @spec enable(t(), String.t()) :: t()
  def enable(%__MODULE__{} = r, feature),
    do: %{r | enabled_features: r.enabled_features ++ [feature]}

  @doc "Disable a feature."
  @spec disable(t(), String.t()) :: t()
  def disable(%__MODULE__{} = r, feature),
    do: %{r | disabled_features: r.disabled_features ++ [feature]}

  # --- Exec-level options (emitted before `review`) ---

  @doc """
  Select a config profile (`--profile`).

  Emitted before the subcommand, as `codex exec --profile <name> review`:
  `codex exec` reads it there and applies it to the subcommand, while
  `codex exec review` rejects it after the subcommand. The CLI layers
  `$CODEX_HOME/<name>.config.toml` on top of the base `config.toml`; a
  missing profile file is not an error.
  """
  @spec profile(t(), String.t()) :: t()
  def profile(%__MODULE__{} = r, name) when is_binary(name),
    do: %{r | exec_level: %{r.exec_level | profile: name}}

  @doc """
  Make an additional directory writable (`--add-dir`, before the subcommand).

  This widens the sandbox: codex may write to `dir` as well as the
  workspace. See the README section on git commits.
  """
  @spec add_dir(t(), String.t()) :: t()
  def add_dir(%__MODULE__{} = r, dir) when is_binary(dir),
    do: %{r | exec_level: %{r.exec_level | add_dirs: r.exec_level.add_dirs ++ [dir]}}

  @doc "Set the agent's working root (`--cd`, before the subcommand)."
  @spec cd(t(), String.t()) :: t()
  def cd(%__MODULE__{} = r, dir) when is_binary(dir),
    do: %{r | exec_level: %{r.exec_level | cd: dir}}

  @doc "Use an open-source provider (`--oss`, before the subcommand)."
  @spec oss(t()) :: t()
  def oss(%__MODULE__{} = r), do: %{r | exec_level: %{r.exec_level | oss: true}}

  @doc """
  Select which local provider to use, `"lmstudio"` or `"ollama"`
  (`--local-provider`, before the subcommand).
  """
  @spec local_provider(t(), String.t()) :: t()
  def local_provider(%__MODULE__{} = r, provider) when is_binary(provider),
    do: %{r | exec_level: %{r.exec_level | local_provider: provider}}

  @doc "Set the color mode: `:always`, `:never`, or `:auto` (`--color`, before the subcommand)."
  @spec color(t(), color_mode()) :: t()
  def color(%__MODULE__{} = r, mode) when mode in [:always, :never, :auto],
    do: %{r | exec_level: %{r.exec_level | color: mode}}

  @doc """
  Route approval requests through automatic review (`--approve-for-me`,
  before the subcommand).

  Codex reviews each approval request itself, using the workspace-write
  sandbox.
  """
  @spec approve_for_me(t()) :: t()
  def approve_for_me(%__MODULE__{} = r),
    do: %{r | exec_level: %{r.exec_level | approve_for_me: true}}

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

  def approval_policy(%__MODULE__{} = r, policy) when policy in [:untrusted, :on_request, :never],
    do: %{r | approval_policy: policy}

  @doc "Enable live web search. Shorthand for `search(r, :live)`."
  @spec search(t()) :: t()
  def search(%__MODULE__{} = r), do: search(r, :live)

  @doc """
  Set the web search mode: `:cached`, `:indexed`, `:live`, or `:disabled`.

  Emitted as the `-c web_search="<mode>"` config override, as
  `CodexWrapper.Exec` does.
  """
  @spec search(t(), web_search_mode()) :: t()
  def search(%__MODULE__{} = r, mode) when mode in [:cached, :indexed, :live, :disabled],
    do: %{r | search: mode}

  @doc """
  Set the source classification for a newly created or forked thread
  (`--thread-source`). Requires codex-cli 0.157.1 or later.
  """
  @spec thread_source(t(), String.t()) :: t()
  def thread_source(%__MODULE__{} = r, source) when is_binary(source),
    do: %{r | thread_source: source}

  @doc "Connect to an existing app server (`--remote`). See `CodexWrapper.Exec.remote/2`."
  @spec remote(t(), String.t()) :: t()
  def remote(%__MODULE__{} = r, address) when is_binary(address),
    do: put_in(r.exec_level.connection.remote, address)

  @doc """
  Name the environment variable holding the remote bearer token
  (`--remote-auth-token-env`). See `CodexWrapper.Exec.remote_auth_token_env/2`.
  """
  @spec remote_auth_token_env(t(), String.t()) :: t()
  def remote_auth_token_env(%__MODULE__{} = r, name) do
    :ok = Connection.allowed_env!(name)
    put_in(r.exec_level.connection.remote_auth_token_env, name)
  end

  @doc "Persistently trust this project (`--trust`). See `CodexWrapper.Exec.trust/1`."
  @spec trust(t()) :: t()
  def trust(%__MODULE__{} = r), do: put_in(r.exec_level.connection.trust, true)

  # --- Typed config fields (`-c`) ---

  @doc """
  Set the reasoning effort (`-c model_reasoning_effort="<effort>"`).

  Any non-empty string the model advertises, for example `"low"`,
  `"medium"` or `"high"`. An empty string raises `ArgumentError`.
  """
  @spec reasoning_effort(t(), String.t()) :: t()
  def reasoning_effort(%__MODULE__{} = r, effort), do: put_field(r, :reasoning_effort, effort)

  @doc """
  Set the reasoning summary (`-c model_reasoning_summary="<value>"`):
  `:auto`, `:concise`, `:detailed` or `:none`.
  """
  @spec reasoning_summary(t(), reasoning_summary()) :: t()
  def reasoning_summary(%__MODULE__{} = r, value), do: put_field(r, :reasoning_summary, value)

  @doc "Set the output verbosity (`-c model_verbosity=\"<value>\"`): `:low`, `:medium` or `:high`."
  @spec verbosity(t(), verbosity()) :: t()
  def verbosity(%__MODULE__{} = r, value), do: put_field(r, :verbosity, value)

  @doc """
  Select who reviews approval requests (`-c approvals_reviewer="<value>"`):
  `:user`, `:auto_review` or `:guardian_subagent` (a legacy value).
  """
  @spec approvals_reviewer(t(), approvals_reviewer()) :: t()
  def approvals_reviewer(%__MODULE__{} = r, value),
    do: put_field(r, :approvals_reviewer, value)

  @doc """
  Enable codex's native rollout token budget
  (`-c features.rollout_budget={enabled=true,...}`).

  `:limit_tokens` (a positive integer) and `:reminder_at_remaining_tokens`
  (a non-empty list of positive integers) are required by codex.
  `:sampling_token_weight` and `:prefill_token_weight` are optional
  positive numbers. Anything else raises `ArgumentError`.

      rollout_budget(r, limit_tokens: 100_000, reminder_at_remaining_tokens: [50_000, 10_000])
  """
  @spec rollout_budget(t(), rollout_budget()) :: t()
  def rollout_budget(%__MODULE__{} = r, opts), do: put_field(r, :rollout_budget, opts)

  defp put_field(r, key, value),
    do: %{r | config_fields: ConfigFields.put(r.config_fields, key, value)}

  # --- Execution ---

  @doc """
  Execute the review command synchronously, returning a parsed `%Result{}`.
  """
  @spec execute(t(), Config.t()) :: {:ok, Result.t()} | {:error, term()}
  def execute(%__MODULE__{} = review, %Config{} = config) do
    Telemetry.span([:codex_wrapper, :review], Telemetry.review_metadata(:review, review), fn ->
      Command.run(__MODULE__, review, config)
    end)
  end

  @doc "Execute with the one-shot observation options documented in `CodexWrapper.ObservedExecution`."
  @spec execute(t(), Config.t(), keyword()) :: {:ok, Result.t()} | {:error, term()}
  def execute(review, config, []), do: execute(review, config)

  def execute(%__MODULE__{} = review, %Config{} = config, opts) do
    Telemetry.span([:codex_wrapper, :review], Telemetry.review_metadata(:review, review), fn ->
      CodexWrapper.ObservedExecution.run(__MODULE__, review, config, opts)
    end)
  end

  @doc """
  Execute the review command with `--json` and return parsed NDJSON events.

  Forces `--json` on the command, runs synchronously, then parses
  each NDJSON line from stdout.
  """
  @spec execute_json(t(), Config.t()) :: {:ok, [JsonLineEvent.t()]} | {:error, term()}
  def execute_json(%__MODULE__{} = review, %Config{} = config) do
    review = %{review | json: true}

    case execute(review, config) do
      {:ok, result} -> {:ok, JsonLineEvent.parse_lines(result.stdout)}
      {:error, _} = err -> err
    end
  end

  @doc "Execute JSON with optional one-shot observation."
  @spec execute_json(t(), Config.t(), keyword()) :: {:ok, [JsonLineEvent.t()]} | {:error, term()}
  def execute_json(%__MODULE__{} = review, %Config{} = config, opts) do
    case execute(%{review | json: true}, config, opts) do
      {:ok, result} -> {:ok, JsonLineEvent.parse_lines(result.stdout)}
      {:error, _} = error -> error
    end
  end

  @doc """
  Execute the review command and return a lazy `Stream` of `%JsonLineEvent{}`.

  Reads NDJSON output line-by-line through the configured
  `CodexWrapper.Runner`. Forces `--json` on the command.
  """
  @spec stream(t(), Config.t()) :: Enumerable.t()
  def stream(%__MODULE__{} = review, %Config{} = config) do
    review = %{review | json: true}

    Telemetry.span_stream(
      [:codex_wrapper, :stream],
      Telemetry.review_metadata(:review, review),
      fn ->
        args = Config.base_args(config) ++ args(review)

        config
        |> Runner.stream_lines(
          config.binary,
          args,
          Command.stdin_opts(review, Config.stream_opts(config)),
          config.timeout
        )
        |> JsonLineEvent.parse_stream()
      end
    )
  end

  # --- Command behaviour ---

  @impl Command
  def args(%__MODULE__{} = r) do
    ExecLevel.args("review", r.exec_level)
    |> add_list("-c", config_overrides(r))
    |> add_list("--enable", r.enabled_features)
    |> add_list("--disable", r.disabled_features)
    |> add_bool("--uncommitted", r.uncommitted)
    |> add_opt("--base", r.base)
    |> add_opt("--commit", r.commit)
    |> add_bool("--strict-config", r.strict_config)
    |> add_opt("--model", r.model)
    |> add_opt("--title", r.title)
    |> add_bool(
      "--dangerously-bypass-approvals-and-sandbox",
      r.dangerously_bypass_approvals_and_sandbox
    )
    |> add_bool("--dangerously-bypass-hook-trust", r.dangerously_bypass_hook_trust)
    |> add_bool("--skip-git-repo-check", r.skip_git_repo_check)
    |> add_bool("--ephemeral", r.ephemeral)
    |> ExecLevel.subcommand_args(r)
    |> add_bool("--ignore-user-config", r.ignore_user_config)
    |> add_bool("--ignore-rules", r.ignore_rules)
    |> add_opt("--output-schema", r.output_schema)
    |> add_bool("--json", r.json)
    |> add_opt("--output-last-message", r.output_last_message)
    |> add_positionals([Command.prompt_arg(r)])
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

  defp add_opt(args, _flag, nil), do: args
  defp add_opt(args, flag, value), do: args ++ [flag, value]
  defp add_bool(args, _flag, false), do: args
  defp add_bool(args, flag, true), do: args ++ [flag]
  defp add_list(args, _flag, []), do: args
  defp add_list(args, flag, values), do: args ++ Enum.flat_map(values, &[flag, &1])

  # --- Port helpers ---

  # `--sandbox` is an `exec`-only flag: `exec review` rejects it outright.
  # `sandbox_mode` is the config key the subcommand does accept, so the
  # builder option folds into the `-c` overrides rather than dropping.
  # User-supplied overrides come first, so an explicit `sandbox/2` call
  # wins on a last-wins CLI.
  defp config_overrides(%__MODULE__{} = r) do
    r.config_overrides ++
      ConfigFields.overrides(r.config_fields) ++
      ExecLevel.config_overrides(r) ++ sandbox_override(r)
  end

  defp sandbox_override(%__MODULE__{} = r) do
    case format_sandbox(effective_sandbox(r)) do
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
