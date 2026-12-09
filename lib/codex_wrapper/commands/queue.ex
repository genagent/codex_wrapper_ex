defmodule CodexWrapper.Commands.Queue do
  @moduledoc """
  Queue a message for an existing session.

  Wraps `codex queue --thread <thread> --message <text>`. `thread` is a
  session id (UUID) or an exact session name.

      config = CodexWrapper.Config.new()
      {:ok, _output} = CodexWrapper.Commands.Queue.add(config, thread_id, "also run the linter")

  ## What it needs at run time

  Codex looks the thread up in its local thread store under
  `$CODEX_HOME`, or on the app server given with `:remote`. An unknown
  thread exits 1 with `failed to queue session message: thread/queue/add
  failed: failed to read thread: ... no rollout found for thread id ...`
  (codex-cli 0.165.0), returned as `{:error, {:exit, 1, output}}`.

  The message travels in argv, so it is visible in the process table, and
  it is subject to the platform's argument length limits.

  ## Options

    * `:resume` - after queueing, try to resume the thread on the local
      daemon or the `:remote` server (`--resume`). A failed resume prints a
      warning and the command still succeeds. Verified in codex-cli 0.167.0
      and 0.174.0
    * `:remote` - app server endpoint: `ws://host:port`, `wss://host:port`,
      `unix://` or `unix://PATH` (`--remote`)
    * `:remote_auth_token_env` - name of the environment variable holding
      the bearer token for a remote websocket (`--remote-auth-token-env`).
      Pass the variable's name, never the token. The name must be listed in
      `config :codex_wrapper, remote_auth_token_envs: [...]`, which is empty
      by default; see `CodexWrapper.Exec.remote_auth_token_env/2`
    * `:profile` - string
    * `:cd` - string; a local server option. `codex queue` does not support
      it with `:remote`, so passing both raises `ArgumentError`
    * `:strict_config` - boolean
    * `:config` (`-c`), `:enable`, `:disable` - string or list

  An unknown option or a value of the wrong type raises `ArgumentError`.

  ## Removed options

  codex-cli 0.167.0 and 0.174.0 reject the flags behind `:model`,
  `:sandbox`, `:local_provider`, `:add_dir`, `:oss`, `:approve_for_me`,
  `:dangerously_bypass_approvals_and_sandbox` and
  `:dangerously_bypass_hook_trust` on `codex queue`. Passing one raises
  `ArgumentError`; a boolean set to `false` is still accepted and emits
  nothing. This is a break in the wrapper itself: it raises whatever CLI is
  installed, including an older one that accepted the flag. They are not turned into `-c` overrides: codex says queued
  messages use the thread's model, and a sandbox that is silently not
  applied would be worse than an error.

  There are no `:image` or `:worktree` options either.
  """

  @behaviour CodexWrapper.Command

  alias CodexWrapper.{Command, Config, Connection}

  @type t :: %__MODULE__{thread: String.t(), message: String.t(), opts: keyword()}

  @enforce_keys [:thread, :message]
  defstruct [:thread, :message, opts: []]

  @strings [
    remote: "--remote",
    remote_auth_token_env: "--remote-auth-token-env",
    profile: "--profile",
    cd: "--cd"
  ]

  @lists [enable: "--enable", disable: "--disable"]

  @flags [resume: "--resume", strict_config: "--strict-config"]

  @removed_values [:model, :sandbox, :local_provider, :add_dir]

  @removed_flags [
    :oss,
    :approve_for_me,
    :dangerously_bypass_approvals_and_sandbox,
    :dangerously_bypass_hook_trust
  ]

  @doc """
  Queue `message` for `thread`. Returns the trimmed output.
  """
  @spec add(Config.t(), String.t(), String.t(), keyword()) :: {:ok, String.t()} | {:error, term()}
  def add(%Config{} = config, thread, message, opts \\ []) do
    Command.run(__MODULE__, new(thread, message, opts), config)
  end

  @doc """
  Build the command, validating its options. Raises `ArgumentError` on an
  empty thread, a non-string message or an invalid or removed option.
  """
  @spec new(String.t(), String.t(), keyword()) :: t()
  def new(thread, message, opts \\ [])

  def new(thread, message, opts) when is_binary(thread) and thread != "" and is_binary(message) do
    Enum.each(opts, &validate!/1)

    if Keyword.has_key?(opts, :remote) and Keyword.has_key?(opts, :cd),
      do: raise(ArgumentError, "options :remote and :cd cannot be combined for Commands.Queue")

    %__MODULE__{thread: thread, message: message, opts: opts}
  end

  def new(thread, message, _opts) do
    raise ArgumentError,
          "queue needs a non-empty thread and a string message, got: " <>
            "#{inspect(thread)}, #{inspect(message)}"
  end

  @impl true
  def args(%__MODULE__{thread: thread, message: message, opts: opts}) do
    ["queue", "--thread=" <> thread, "--message=" <> message] ++ Enum.flat_map(opts, &option/1)
  end

  @impl true
  def parse_output(stdout, 0), do: {:ok, String.trim(stdout)}
  def parse_output(stdout, exit_code), do: {:error, {:exit, exit_code, stdout}}

  defp option({:config, values}), do: Enum.flat_map(List.wrap(values), &["-c", &1])
  defp option({key, false}) when key in @removed_flags, do: []

  defp option({key, value}) do
    cond do
      flag = @strings[key] -> ["#{flag}=#{value}"]
      flag = @lists[key] -> Enum.map(List.wrap(value), &"#{flag}=#{&1}")
      flag = @flags[key] -> if value, do: [flag], else: []
    end
  end

  defp validate!({key, false}) when key in @removed_flags, do: :ok

  defp validate!({key, _value}) when key in @removed_values or key in @removed_flags do
    raise ArgumentError,
          "option #{inspect(key)} was removed from Commands.Queue: " <>
            "`codex queue` no longer accepts it"
  end

  defp validate!({:remote_auth_token_env, name}), do: Connection.allowed_env!(name)

  defp validate!({key, value}) when is_atom(key) do
    valid? =
      cond do
        Keyword.has_key?(@strings, key) -> is_binary(value)
        Keyword.has_key?(@lists, key) or key == :config -> strings?(value)
        Keyword.has_key?(@flags, key) -> is_boolean(value)
        true -> raise ArgumentError, "unknown option #{inspect(key)} for Commands.Queue"
      end

    unless valid?,
      do: raise(ArgumentError, "invalid value for option #{inspect(key)}: #{inspect(value)}")
  end

  defp validate!(other),
    do: raise(ArgumentError, "expected a keyword option, got: #{inspect(other)}")

  defp strings?(value),
    do: is_binary(value) or (is_list(value) and value != [] and Enum.all?(value, &is_binary/1))
end
