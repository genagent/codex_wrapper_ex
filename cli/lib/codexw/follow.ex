defmodule Codexw.Follow do
  @moduledoc """
  Follow a rollout with `CodexWrapper.History.follow/2`.

  The library does the tailing (saved position, partial lines, truncated
  or replaced logs, a rollout codex compresses mid-follow). This module
  only maps CLI options onto it.
  """

  alias CodexWrapper.History
  alias Codexw.Render

  @type opts :: [
          from_start: boolean(),
          interval_ms: pos_integer(),
          until_turn_end: boolean(),
          max_idle_ms: pos_integer() | nil,
          on_record: (History.entry() -> any())
        ]

  @doc "Follow `path`. Returns `:ok` when a stop condition is met."
  @spec run(String.t(), opts()) :: :ok | {:error, term()}
  def run(path, opts) do
    on_record = opts[:on_record] || fn _ -> :ok end

    path
    |> History.follow(
      from: if(opts[:from_start], do: :start, else: :end),
      interval: opts[:interval_ms] || 500,
      idle_timeout: opts[:max_idle_ms] || :infinity,
      on_reset: :emit,
      until: if(opts[:until_turn_end], do: &turn_end?/1)
    )
    |> Enum.each(fn
      {:reset, why} -> IO.puts(:stderr, "-- rollout #{why}; reading from the start")
      entry -> on_record.(entry)
    end)
  rescue
    e in File.Error ->
      {:error, {:read, e.reason}}

    e in ArgumentError ->
      if e.message =~ ":zstd",
        do: {:error, {:unsupported, :zstd}},
        else: reraise(e, __STACKTRACE__)
  end

  @doc "Whether an entry ends a turn."
  @spec turn_end?(History.entry() | map()) :: boolean()
  def turn_end?(entry), do: entry |> Render.normalize() |> Render.turn_end?()

  @doc "An entry as the line codex wrote, for `--json`."
  @spec to_map(History.entry()) :: map()
  def to_map(%{type: nil, payload: payload}), do: payload

  def to_map(entry) do
    for {k, v} <- entry, v != nil, into: %{}, do: {Atom.to_string(k), v}
  end
end
