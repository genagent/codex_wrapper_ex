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
  # Raises unless `name` looks like an environment variable name. The value
  # may be a token passed by mistake, so it is never echoed.
  @spec env_name!(term()) :: :ok
  def env_name!(name) do
    if is_binary(name) and name =~ ~r/\A[A-Za-z_][A-Za-z0-9_]*\z/ do
      :ok
    else
      raise ArgumentError,
            ":remote_auth_token_env expects an environment variable name, not a token"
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
