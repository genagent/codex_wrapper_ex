defmodule CodexWrapper.Connection do
  @moduledoc false

  # `--remote`, `--remote-auth-token-env` and `--trust`, shared by Exec,
  # ExecResume, ExecFork and Review. Verified in the help of codex-cli
  # 0.174.0, which lists them on `exec` and each of its subcommands.

  @type t :: %__MODULE__{
          remote: String.t() | nil,
          remote_auth_token_env: String.t() | nil,
          trust: boolean()
        }

  defstruct [:remote, :remote_auth_token_env, trust: false]

  @doc false
  # Raises unless the application lists `name` under
  # `:remote_auth_token_envs`. A token can look exactly like a variable name,
  # so only configuration can tell them apart. The list is empty by default,
  # and a rejected value is never echoed.
  @spec allowed_env!(term()) :: :ok
  def allowed_env!(name) do
    allowed = List.wrap(Application.get_env(:codex_wrapper, :remote_auth_token_envs, []))

    if is_binary(name) and name in allowed do
      :ok
    else
      raise ArgumentError,
            ":remote_auth_token_env must be an environment variable name listed in " <>
              "`config :codex_wrapper, remote_auth_token_envs: [...]` (empty by default). " <>
              "The rejected value is not shown, in case it is a token"
    end
  end

  @doc false
  @spec args(t()) :: [String.t()]
  def args(%__MODULE__{} = c) do
    value("--remote", c.remote) ++
      value("--remote-auth-token-env", c.remote_auth_token_env) ++
      if(c.trust, do: ["--trust"], else: [])
  end

  defp value(_flag, nil), do: []
  defp value(flag, value), do: [flag, value]
end
