defmodule CodexWrapper.ConnectionTest do
  use ExUnit.Case, async: true

  alias CodexWrapper.{Exec, ExecFork, ExecResume, Review}

  @builders [
    {Exec, ["prompt"]},
    {ExecResume, []},
    {ExecFork, ["abc-123"]},
    {Review, []}
  ]

  @flags ["--remote", "--remote-auth-token-env", "--trust"]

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

      test "rejects a token without echoing it" do
        command = apply(@module, :new, @new_args)

        for bad <- ["sk-secret.value", "secret value", "", "1SECRET", "SECRET\n", nil] do
          error =
            assert_raise ArgumentError, ~r/environment variable name/, fn ->
              @module.remote_auth_token_env(command, bad)
            end

          refute error.message =~ ~r/secret/i
        end
      end
    end
  end

  test "subcommand builders emit the flags after the subcommand" do
    for {module, new_args, subcommand} <- [
          {ExecResume, [], "resume"},
          {ExecFork, ["abc-123"], "fork"},
          {Review, [], "review"}
        ] do
      args = module |> apply(:new, new_args) |> module.trust() |> module.args()

      assert Enum.find_index(args, &(&1 == "--trust")) >
               Enum.find_index(args, &(&1 == subcommand))
    end
  end
end
