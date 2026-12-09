defmodule CodexWrapper.History.Line do
  @moduledoc """
  One line of a rollout and its place in it, from
  `CodexWrapper.History.lines/2`.

  `offset` is where the line starts, counted in bytes without compression.
  `bytes` is the line as written, with its line end; a line cut by
  `:max_line_bytes`, or the last line of a compressed log, has none.
  """

  alias CodexWrapper.History

  @enforce_keys [:offset, :bytes]
  defstruct [:offset, :bytes]

  @type t :: %__MODULE__{offset: non_neg_integer(), bytes: binary()}

  @doc """
  Parse the line into a `t:CodexWrapper.History.entry/0`, as
  `CodexWrapper.History.parse_line/1` does: a byte that is not valid UTF-8
  is replaced instead of losing the entry. Returns `:error` for a line
  that is not JSON, such as a blank or cut one.

      iex> line = %CodexWrapper.History.Line{offset: 0, bytes: ~s({"type":"x","payload":{}}\\n)}
      iex> CodexWrapper.History.Line.entry(line)
      {:ok, %{timestamp: nil, type: "x", payload: %{}, ordinal: nil}}
  """
  @spec entry(t()) :: {:ok, History.entry()} | :error
  def entry(%__MODULE__{bytes: bytes}), do: History.parse_line(bytes)

  @doc """
  Where the line after this one starts reading: `offset` plus the size of
  `bytes`. For a cut line this is inside it, and
  `CodexWrapper.History.lines/2` from there passes the rest of the line.
  """
  @spec next_offset(t()) :: non_neg_integer()
  def next_offset(%__MODULE__{offset: offset, bytes: bytes}), do: offset + byte_size(bytes)
end
