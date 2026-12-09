defmodule CodexWrapper.ConnectionTest do
  # Sets the application's token env allowlist, so it cannot run async.
  use ExUnit.Case, async: false

  alias CodexWrapper.Commands.Queue
  alias CodexWrapper.{Exec, ExecFork, ExecResume, Review}

  @builders [
    {Exec, ["prompt"]},
    {ExecResume, []},
    {ExecFork, ["abc-123"]},
    {Review, []}
  ]

  @flags ["--remote", "--remote-auth-token-env", "--trust"]

  # Shaped exactly like a variable name.
  @token "sk_live_4f9aQ2LmZx81TOKEN"

  setup do
    previous = Application.fetch_env(:codex_wrapper, :remote_auth_token_envs)
    Application.put_env(:codex_wrapper, :remote_auth_token_envs, ["CODEX_REMOTE_TOKEN"])

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:codex_wrapper, :remote_auth_token_envs, value)
        :error -> Application.delete_env(:codex_wrapper, :remote_auth_token_envs)
      end
    end)
  end

  for {module, new_args} <- @builders do
    describe inspect(module) do
      @module module
      @new_args new_args

      test "emits nothing by default" do
        args = @module.args(apply(@module, :new, @new_args))

        refute Enum.any?(@flags, &(&1 in args))
      end

      test "emits remote, token env name and trust" do
        args =
          @module
          |> apply(:new, @new_args)
          |> @module.remote("ws://host:1")
          |> @module.remote_auth_token_env("CODEX_REMOTE_TOKEN")
          |> @module.trust()
          |> @module.args()

        expected =
          ["--remote", "ws://host:1", "--remote-auth-token-env", "CODEX_REMOTE_TOKEN"] ++
            ["--trust"]

        start = Enum.find_index(args, &(&1 == "--remote"))
        assert Enum.slice(args, start, length(expected)) == expected
      end

      test "rejects anything not on the allowlist without echoing it" do
        command = apply(@module, :new, @new_args)

        for bad <- [@token, "OTHER_SECRET", "sk-secret.value", "", nil] do
          error =
            assert_raise ArgumentError, ~r/remote_auth_token_envs/, fn ->
              @module.remote_auth_token_env(command, bad)
            end

          refute error.message =~ ~r/secret|sk_live/i
        end
      end
    end
  end

  test "an identifier-shaped token never reaches argv or the error" do
    for {module, new_args} <- @builders do
      command = apply(module, :new, new_args)

      {argv, message} =
        try do
          {command |> module.remote_auth_token_env(@token) |> module.args(), ""}
        rescue
          error in ArgumentError -> {module.args(command), Exception.message(error)}
        end

      assert message =~ "remote_auth_token_envs"
      refute message =~ @token
      refute Enum.any?(argv, &(&1 =~ @token))
    end

    error =
      assert_raise ArgumentError, fn ->
        Queue.new("t", "m", remote_auth_token_env: @token)
      end

    refute Exception.message(error) =~ @token
  end

  test "no name is accepted while the allowlist is unset" do
    Application.delete_env(:codex_wrapper, :remote_auth_token_envs)

    assert_raise ArgumentError, ~r/empty by default/, fn ->
      Exec.remote_auth_token_env(Exec.new("p"), "CODEX_REMOTE_TOKEN")
    end

    assert_raise ArgumentError, ~r/empty by default/, fn ->
      Queue.new("t", "m", remote_auth_token_env: "CODEX_REMOTE_TOKEN")
    end
  end

  test "subcommand builders emit the flags after the subcommand" do
    for {module, new_args, subcommand} <- [
          {ExecResume, [], "resume"},
          {ExecFork, ["abc-123"], "fork"},
          {Review, [], "review"}
        ] do
      args =
        module
        |> apply(:new, new_args)
        |> module.remote("ws://host:1")
        |> module.remote_auth_token_env("CODEX_REMOTE_TOKEN")
        |> module.trust()
        |> module.args()

      position = Enum.find_index(args, &(&1 == subcommand))

      for flag <- @flags do
        assert Enum.find_index(args, &(&1 == flag)) > position,
               "#{flag} is not after #{subcommand}: #{inspect(args)}"
      end
    end
  end
end
