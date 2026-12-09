defmodule CodexWrapper.History.SessionSummary do
  @moduledoc """
  Summary of one rollout file, taken from its name and `File.stat/1`.

  See `CodexWrapper.History.list_sessions/2`. The file is not opened, so
  the summary carries no content fields; read the session for those.

  `started_at` is the timestamp codex puts in the file name
  (`rollout-<YYYY-MM-DDTHH-MM-SS>-<id>`), in local time with no zone, so it
  is a `NaiveDateTime`.

  `id` is the thread id, the one `codex resume` takes. A reverted thread's
  rollout is named `rollout-<timestamp>-<thread id>_<rollout id>`; `id` is
  then the thread id and `rollout_id` the part after the `_`. It is `nil`
  for an ordinary name.
  """

  @enforce_keys [:id, :path, :archived?, :compressed?, :size_bytes]
  defstruct [
    :id,
    :rollout_id,
    :path,
    :started_at,
    :archived?,
    :compressed?,
    :size_bytes,
    :modified_at
  ]

  @type t :: %__MODULE__{
          id: String.t(),
          rollout_id: String.t() | nil,
          path: String.t(),
          started_at: NaiveDateTime.t() | nil,
          archived?: boolean(),
          compressed?: boolean(),
          size_bytes: non_neg_integer(),
          modified_at: DateTime.t() | nil
        }
end

defmodule CodexWrapper.History.SessionLog do
  @moduledoc """
  One session read by `CodexWrapper.History.read_session/2`.

  `entries` is a lazy stream of `t:CodexWrapper.History.entry/0`. Each
  enumeration reopens the file, so it can be enumerated more than once,
  and a stream that is never enumerated never opens it. `meta` is the
  payload of the leading `session_meta` entry, or `nil` when the file does
  not start with one.
  """

  @enforce_keys [:id, :path, :entries]
  defstruct [:id, :path, :meta, :entries]

  @type t :: %__MODULE__{
          id: String.t(),
          path: String.t(),
          meta: map() | nil,
          entries: Enumerable.t()
        }
end

defmodule CodexWrapper.History do
  @moduledoc """
  Read-side access to codex's persisted session rollouts.

  Codex writes each persisted session to a rollout file of JSON lines under
  `$CODEX_HOME` (default `~/.codex`):

    * `sessions/YYYY/MM/DD/rollout-<timestamp>-<id>.jsonl`
    * `sessions/YYYY/MM/DD/rollout-<timestamp>-<id>.jsonl.zst`
    * `archived_sessions/rollout-<timestamp>-<id>.jsonl` and `.jsonl.zst`

  Codex compresses rollouts with zstd and moves them when they are
  archived, so a session's path can change between a listing and a read.
  `find_session/2` and `read_session/2` resolve the id when they are
  called.

  A reverted thread gets a new rollout named
  `rollout-<timestamp>-<thread id>_<rollout id>.jsonl`. Its summary's `id`
  is the thread id and `rollout_id` the rest, so one thread can have more
  than one rollout file. See "One thread, several rollouts" below.

  ## Lookups

    * `list_sessions/2` with `cwd: dir` keeps sessions whose `session_meta`
      records `dir` as their working directory.
    * `latest_session/3` is the newest session started in a directory.
    * `resolve_session/2` takes a full thread id or a unique prefix of one,
      such as the short id a user copies from a listing.

  ## One thread, several rollouts

  `list_sessions/2` lists every rollout file, so a reverted thread can
  appear more than once with the same `id` and different `rollout_id`s, as
  the Rust crate's `list` does. Lookups by id (`find_session/2`,
  `resolve_session/2`, `read_session/2`) return one file: an active one
  before an archived one, then the first in `list_sessions/2`'s default
  order, newest `started_at` first. When two rollouts of a thread have the
  same timestamp, the reverted one (with a `rollout_id`) comes first; that
  is also where the Rust crate's newest-first order puts it.

  This module only reads. Archive, unarchive and delete go through the CLI
  with `CodexWrapper.Commands.Archive`. It covers rollout files only, not
  `session_index.jsonl`, `thread_history_1.sqlite` or the app-server's
  paginated thread view.

  ## Entries

  Each line is decoded on its own. Lines with codex's envelope
  (`timestamp`, `type`, `payload`, and `ordinal` in newer files) become
  `%{timestamp: ..., type: ..., payload: ..., ordinal: ...}` with the
  payload left as decoded JSON. Unknown types pass through unchanged.
  Lines without the envelope, from older files, come back with
  `type: nil` and the whole decoded line as `payload`. Malformed lines are
  skipped.

  `CodexWrapper.History.Entry.record/1` says what an entry means: a
  prompt, a message, a tool call or its result, the start, context and end
  of a turn, or the session's metadata.

  ## Large and compressed files

  Rollouts can be hundreds of megabytes. `read_session/2` returns entries
  as a lazy stream: plain files are read line by line, and `.jsonl.zst`
  files are decompressed in chunks through a `:zstd` context, so memory
  use stays bounded by the longest line.

  `:zstd` ships with OTP 28 and later. On OTP 27, reading a compressed
  rollout returns `{:error, {:unsupported, :zstd}}`; plain rollouts still
  read, and `list_sessions/2` lists both. A compressed rollout's working
  directory cannot be read on OTP 27 either, so it never matches a `:cwd`
  filter there.

  ## Following a running session

  `read_from/2` returns what was appended since a saved
  `CodexWrapper.History.Position`, and notices a log that was truncated
  or replaced. `follow/2` wraps it in a polling stream. Offsets are
  counted without compression, so a position survives codex compressing
  the rollout, and either the plain or the `.zst` path can be passed.

      path
      |> CodexWrapper.History.follow(from: :start, idle_timeout: 5_000)
      |> Enum.each(&IO.inspect/1)

  ## Line by line

  `lines/2` gives each line as written, with its offset, also lines that
  are not JSON, and can cut long ones with `:max_line_bytes`, so a tool can
  look at the end of a large rollout without reading all of it.

  ## Usage

      {:ok, history} = CodexWrapper.History.home()

      {:ok, sessions} =
        CodexWrapper.History.list_sessions(history, archived: :all, limit: 20)

      {:ok, log} = CodexWrapper.History.read_session(history, hd(sessions).id)
      log.meta["cwd"]
      Enum.take(log.entries, 5)
  """

  alias CodexWrapper.History.{Follow, Log, Position, SessionLog, SessionSummary}

  @enforce_keys [:root]
  defstruct [:root]

  @type t :: %__MODULE__{root: String.t()}

  @typedoc """
  One rollout line. `type` is `nil` for a line without codex's envelope;
  `payload` is then the whole decoded line.
  """
  @type entry :: %{
          timestamp: String.t() | nil,
          type: String.t() | nil,
          payload: term(),
          ordinal: integer() | nil
        }

  @type list_opt ::
          {:archived, boolean() | :all}
          | {:after, NaiveDateTime.t()}
          | {:before, NaiveDateTime.t()}
          | {:limit, pos_integer()}
          | {:sort, :recency_desc | :recency_asc}
          | {:cwd, String.t()}

  @type latest_opt ::
          {:archived, boolean() | :all}
          | {:after, NaiveDateTime.t()}
          | {:before, NaiveDateTime.t()}

  @chunk_bytes 65_536
  @meta_scan 8
  # `rollout-<timestamp>-<thread id>[_<rollout id>].jsonl[.zst]`. Codex names
  # a reverted thread's rollout with the `_<rollout id>` part.
  @name ~r/^rollout-(?<stamp>\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2})-(?<id>[^_]+)(?:_(?<rollout>.+))?\.jsonl(?<zst>\.zst)?$/

  @doc """
  The history under `$CODEX_HOME`, or `~/.codex` when it is unset or empty.

  Returns `{:error, :no_home}` when neither can be determined. The
  directory does not have to exist; listing a missing tree returns `[]`.
  """
  @spec home() :: {:ok, t()} | {:error, :no_home}
  def home do
    case System.get_env("CODEX_HOME") do
      home when is_binary(home) and home != "" ->
        {:ok, at(home)}

      _ ->
        case System.user_home() do
          nil -> {:error, :no_home}
          user_home -> {:ok, at(Path.join(user_home, ".codex"))}
        end
    end
  end

  @doc "The history rooted at `path`, a codex home directory."
  @spec at(Path.t()) :: t()
  def at(path) when is_binary(path), do: %__MODULE__{root: Path.expand(path)}

  @doc "The history's root directory."
  @spec root(t()) :: String.t()
  def root(%__MODULE__{root: root}), do: root

  @doc """
  List rollout files, newest first by default.

  ## Options

    * `:archived` - `false` (default) lists `sessions/` only, `true` lists
      `archived_sessions/` only, `:all` lists both.
    * `:after` / `:before` - keep sessions whose `started_at` is strictly
      after or before this `NaiveDateTime`.
    * `:limit` - keep at most this many, after sorting.
    * `:sort` - `:recency_desc` (default) or `:recency_asc`, by
      `started_at`, then id, then rollout id.
    * `:cwd` - keep sessions whose metadata records this working
      directory. See "Working directory" below.

  A session present as both `.jsonl` and `.jsonl.zst` is listed once,
  preferring the plain file. Each rollout of a reverted thread is listed;
  see "One thread, several rollouts" in the module docs.

  ## Working directory

  The other filters use only file names. `:cwd` has to open each candidate
  and read its first non-blank line: the `cwd` of its payload (or of the
  line itself, in older files without codex's envelope) must equal `dir`
  exactly, as a string. The path is not expanded or normalized, so pass it
  the way codex records it, usually an absolute path such as
  `File.cwd!()`. Files with no recorded `cwd`, files that cannot be read,
  and, on OTP 27, compressed rollouts never match. Files are opened in
  sorted order and only until `:limit` is reached.
  """
  @spec list_sessions(t(), [list_opt()]) :: {:ok, [SessionSummary.t()]}
  def list_sessions(%__MODULE__{} = history, opts \\ []) do
    archived = Keyword.get(opts, :archived, false)

    unless archived in [true, false, :all] do
      raise ArgumentError, ":archived must be true, false or :all, got: #{inspect(archived)}"
    end

    sessions =
      history
      |> rollout_paths(archived)
      |> Enum.flat_map(&summary/1)
      |> dedupe()
      |> filter_time(Keyword.get(opts, :after), &(NaiveDateTime.compare(&1, &2) == :gt))
      |> filter_time(Keyword.get(opts, :before), &(NaiveDateTime.compare(&1, &2) == :lt))
      |> sort(Keyword.get(opts, :sort, :recency_desc))
      |> filter_cwd(Keyword.get(opts, :cwd))
      |> limit(Keyword.get(opts, :limit))

    {:ok, sessions}
  end

  @doc """
  The newest session started in `dir`.

  The first entry of `list_sessions(history, cwd: dir)`, newest first, so
  only as many rollouts are opened as it takes to find one. `dir` is
  compared as `:cwd` compares it. `opts` takes `list_sessions/2`'s
  `:archived`, `:after` and `:before`; `:cwd`, `:sort` and `:limit` raise
  `ArgumentError`, because this function sets them.

  Returns `{:error, :not_found}` when no session matches.
  """
  @spec latest_session(t(), String.t(), [latest_opt()]) ::
          {:ok, SessionSummary.t()} | {:error, :not_found}
  def latest_session(%__MODULE__{} = history, dir, opts \\ []) when is_binary(dir) do
    case Keyword.take(opts, [:cwd, :sort, :limit]) do
      [] ->
        :ok

      [{key, _} | _] ->
        raise ArgumentError, "latest_session/3 sets #{inspect(key)} itself; do not pass it"
    end

    {:ok, sessions} =
      list_sessions(history, opts ++ [cwd: dir, sort: :recency_desc, limit: 1])

    case sessions do
      [summary] -> {:ok, summary}
      [] -> {:error, :not_found}
    end
  end

  @doc """
  Find the rollout file for a session id, active or archived.

  `id` is a thread id. When the thread has more than one rollout, an active
  file wins over an archived one, then the newest; see "One thread, several
  rollouts" in the module docs.

  Returns `{:error, :not_found}` when no file matches.
  """
  @spec find_session(t(), String.t()) :: {:ok, SessionSummary.t()} | {:error, :not_found}
  def find_session(%__MODULE__{} = history, id) when is_binary(id) do
    if valid_id?(id) do
      history
      |> rollout_paths(:all, ["rollout-*-#{id}.jsonl*", "rollout-*-#{id}_*.jsonl*"])
      |> Enum.flat_map(&summary/1)
      |> Enum.filter(&(&1.id == id))
      |> dedupe()
      |> preferred()
      |> case do
        [] -> {:error, :not_found}
        [summary | _] -> {:ok, summary}
      end
    else
      {:error, :not_found}
    end
  end

  @doc """
  Find a session by full thread id or by a unique prefix of one.

  Searches active and archived rollouts. An exact id match wins, even when
  the same string is also a prefix of other ids. Otherwise the prefix must
  match exactly one id. Matching is case-sensitive, and an empty reference
  or one with glob characters or a path separator matches nothing. Only
  thread ids are matched, not the rollout id of a reverted thread; the
  rollouts of one thread are one match, chosen as `find_session/2` chooses.

  Returns `{:ok, summary}` as `find_session/2` would for the matched id,
  `{:error, {:ambiguous, ids}}` with the matching ids sorted when the
  prefix matches more than one, or `{:error, :not_found}`.
  """
  @spec resolve_session(t(), String.t()) ::
          {:ok, SessionSummary.t()} | {:error, :not_found | {:ambiguous, [String.t()]}}
  def resolve_session(%__MODULE__{} = history, ref) when is_binary(ref) do
    if valid_id?(ref) do
      # The wildcard only narrows the candidates: its leading `*` can also
      # match inside the timestamp, so the parsed id is checked as well.
      matches =
        history
        |> rollout_paths(:all, ["rollout-*-#{ref}*.jsonl*"])
        |> Enum.flat_map(&summary/1)
        |> Enum.filter(&String.starts_with?(&1.id, ref))
        |> dedupe()
        |> preferred()

      case Enum.find(matches, &(&1.id == ref)) do
        nil -> resolve_prefix(matches)
        exact -> {:ok, exact}
      end
    else
      {:error, :not_found}
    end
  end

  defp resolve_prefix([]), do: {:error, :not_found}

  defp resolve_prefix([first | _] = matches) do
    case matches |> Enum.map(& &1.id) |> Enum.uniq() |> Enum.sort() do
      [_id] -> {:ok, first}
      ids -> {:error, {:ambiguous, ids}}
    end
  end

  @doc """
  Read a session by id.

  Resolves the id with `find_session/2` and reads the leading
  `session_meta` entry. `entries` stays lazy; see
  `CodexWrapper.History.SessionLog`. If the file moves between the lookup
  and the read, the lookup runs once more.

  Returns `{:error, :not_found}`, `{:error, {:unsupported, :zstd}}` for a
  compressed rollout on OTP 27, or `{:error, {:read, reason}}`.
  """
  @spec read_session(t(), String.t()) ::
          {:ok, SessionLog.t()} | {:error, :not_found | {:unsupported, :zstd} | {:read, term()}}
  def read_session(%__MODULE__{} = history, id) when is_binary(id) do
    with {:ok, summary} <- find_session(history, id),
         {:error, {:read, :enoent}} <- read_summary(summary),
         {:ok, summary} <- find_session(history, id) do
      read_summary(summary)
    end
  end

  @doc """
  Stream the entries of one rollout file by path.

  Raises `File.Error` when enumeration cannot open the file, and
  `ArgumentError` for a `.zst` file when `:zstd` is unavailable.
  """
  @spec stream_entries(Path.t()) :: Enumerable.t()
  def stream_entries(path) when is_binary(path) do
    path
    |> stream_lines()
    |> Stream.flat_map(&decode_line/1)
  end

  @doc """
  Parse one rollout line into a `t:entry/0`.

  Returns `:error` for a line that is not JSON. A byte that is not valid
  UTF-8 is replaced instead of losing the entry.

      iex> CodexWrapper.History.parse_line(~s({"type":"event_msg","payload":{"type":"x"}}))
      {:ok, %{timestamp: nil, type: "event_msg", payload: %{"type" => "x"}, ordinal: nil}}
  """
  @spec parse_line(String.t()) :: {:ok, entry()} | :error
  def parse_line(line) when is_binary(line) do
    case line |> String.replace_invalid() |> decode_line() do
      [entry] -> {:ok, entry}
      [] -> :error
    end
  end

  @typedoc "An entry and the byte offset (without compression) where its line starts."
  @type chunk_entry :: %{offset: non_neg_integer(), entry: entry()}

  @typedoc "Why a positioned read failed."
  @type read_error :: {:read, term()} | {:unsupported, :zstd}

  @doc """
  Read the entries appended to a rollout since `position`.

  Call it repeatedly, passing back the returned position, to follow a
  running session. A last line codex has not finished writing is left
  for the next call; a complete line that is not JSON is skipped. Unlike
  `read_session/2`, the entries include the `session_meta` line.

  `path` may name the plain or the `.zst` file; whichever exists is read.
  A compressed log is decompressed from the start on every call, and its
  last line needs no newline, since nothing more is written to it.

  Returns `{:ok, {:appended, entries, next_position}}` (entries may be
  empty), `{:ok, :truncated}` when the log is now shorter than
  `position`, or `{:ok, :replaced}` when the bytes at its start or before
  `position` are not the ones read earlier. After either, start again
  from `%Position{}`. Returns `{:error, {:read, reason}}`, or
  `{:error, {:unsupported, :zstd}}` for a compressed log on OTP 27.
  """
  @spec read_from(Path.t(), Position.t()) ::
          {:ok, {:appended, [entry()], Position.t()} | :truncated | :replaced}
          | {:error, read_error()}
  def read_from(path, %Position{} = position \\ %Position{}) do
    case Follow.read_chunk(path, position, []) do
      {:ok, {:appended, records, next}} -> {:ok, {:appended, Enum.map(records, & &1.entry), next}}
      other -> other
    end
  end

  @doc """
  Like `read_from/2`, but gives each entry with its byte offset and can
  stop after about `:max_bytes`.

  An entry that would go past `:max_bytes` is left for the next read,
  except that the first one is always returned. Repeat until no entries
  come back to reach the end. Pass an entry's offset to
  `Position.at_offset/2` to read from it again later. The limit does not
  apply to a compressed log.

  ## Options

    * `:max_bytes` - read at most about this many bytes (default: no limit)
  """
  @spec read_chunk(Path.t(), Position.t(), keyword()) ::
          {:ok, {:appended, [chunk_entry()], Position.t()} | :truncated | :replaced}
          | {:error, read_error()}
  def read_chunk(path, %Position{} = position, opts \\ []),
    do: Follow.read_chunk(path, position, opts)

  @doc """
  A lazy stream of the entries codex appends to a rollout.

  Polls with `read_from/2`. The stream does not end on its own unless
  `:idle_timeout` or `:until` is given. It raises `File.Error` if the log
  cannot be read, and `ArgumentError` for a compressed log on OTP 27. To
  resume across restarts, call `read_from/2` in your own loop and save
  the position.

  ## Options

    * `:from` - `:end` (default), `:start`, `{:before_end, bytes}`, or a
      `CodexWrapper.History.Position`
    * `:interval` - poll interval in ms (default `500`)
    * `:idle_timeout` - end after this many ms without a new entry
      (default `:infinity`)
    * `:until` - `fn entry -> boolean end`; end after the first entry for
      which it returns true (that entry is included)
    * `:on_reset` - when the log is truncated or replaced: `:restart`
      (default; read it again from the start), `:emit` (also emit
      `{:reset, :truncated | :replaced}`), or `:halt`

        CodexWrapper.History.follow(path,
          until: &match?(%{type: "event_msg", payload: %{"type" => "task_complete"}}, &1)
        )
  """
  @spec follow(Path.t(), keyword()) :: Enumerable.t()
  def follow(path, opts \\ []), do: Follow.follow(path, opts)

  @typedoc "Where `lines/2` starts."
  @type lines_from :: non_neg_integer() | {:before_end, non_neg_integer()}

  @type lines_opt :: {:from, lines_from()} | {:max_line_bytes, pos_integer() | :infinity}

  @doc """
  A lazy stream of a rollout's lines, one `CodexWrapper.History.Line` at a
  time, holding only that line in memory.

  Unlike `read_chunk/3` this gives every line as written, also a blank one
  or one that is not JSON, and does not check that the log is the one an
  offset came from. `CodexWrapper.History.Line.entry/1` parses a line, and
  `CodexWrapper.History.Entry.record/1` types the entry.

  The stream ends at the end of the log. A last line codex has not
  finished writing is not given; to continue later, call `lines/2` again
  from the last line's `CodexWrapper.History.Line.next_offset/1`. Each
  enumeration reopens the file.

  `path` may name the plain or the `.zst` file; whichever exists is read.
  Offsets are counted without compression. A compressed log is
  decompressed as it is read, from its start, and its last line is
  complete without a line end, since nothing more is written to it;
  `compressed?/1` tells when there is no need to read on. With
  `{:before_end, bytes}`, that part of a compressed log is held in memory.

  ## Options

    * `:from` - a byte offset (default `0`), or `{:before_end, bytes}` for
      `bytes` before the end of the log, or the start of a shorter one.
      From a place inside a line, reading starts at the next one.
    * `:max_line_bytes` - cut lines after this many bytes. The rest of such
      a line is passed over and never held in memory. A cut line has no
      line end, and is given without waiting for one. Default `:infinity`.

  Enumeration raises `File.Error` when the log cannot be read, also with
  reason `:eof` when it is shorter than an offset given in `:from`,
  `ArgumentError` for a compressed log when `:zstd` is unavailable (OTP
  27), and the error `:zstd` raises for a corrupt one.

      path
      |> CodexWrapper.History.lines(from: {:before_end, 65_536})
      |> Stream.map(&CodexWrapper.History.Line.entry/1)
      |> Enum.flat_map(fn
        {:ok, entry} -> List.wrap(CodexWrapper.History.Entry.record(entry))
        :error -> []
      end)
  """
  @spec lines(Path.t(), [lines_opt()]) :: Enumerable.t()
  def lines(path, opts \\ []) when is_binary(path) and is_list(opts) do
    from = lines_from(Keyword.get(opts, :from, 0))
    max = max_line_bytes(Keyword.get(opts, :max_line_bytes, :infinity))
    Log.line_stream(path, from, max)
  end

  defp lines_from(offset) when is_integer(offset) and offset >= 0, do: {:offset, offset}

  defp lines_from({:before_end, bytes} = from) when is_integer(bytes) and bytes >= 0, do: from

  defp lines_from(other),
    do:
      raise(
        ArgumentError,
        ":from must be a byte offset or {:before_end, bytes}, got: #{inspect(other)}"
      )

  defp max_line_bytes(max) when (is_integer(max) and max > 0) or max == :infinity, do: max

  defp max_line_bytes(other),
    do: raise(ArgumentError, ":max_line_bytes must be a positive integer, got: #{inspect(other)}")

  @doc """
  Whether codex has compressed this rollout: only its `.jsonl.zst` file
  exists. Codex restores the plain file before it writes more, so there is
  nothing new to read until then. `path` may name either file.

  Returns `{:error, {:read, reason}}` when neither can be opened. Needs no
  `:zstd`.
  """
  @spec compressed?(Path.t()) :: {:ok, boolean()} | {:error, {:read, term()}}
  def compressed?(path) when is_binary(path), do: Log.compressed_path?(path)

  # --- Reading ---

  defp read_summary(%SessionSummary{compressed?: true} = summary) do
    if zstd?(), do: read_file(summary), else: {:error, {:unsupported, :zstd}}
  end

  defp read_summary(summary), do: read_file(summary)

  defp read_file(%SessionSummary{id: id, path: path}) do
    entries = stream_entries(path)

    meta =
      entries
      |> Enum.take(@meta_scan)
      |> Enum.find_value(fn
        %{type: "session_meta", payload: payload} -> payload
        _ -> nil
      end)

    {:ok, %SessionLog{id: id, path: path, meta: meta, entries: entries}}
  rescue
    error in File.Error -> {:error, {:read, error.reason}}
  end

  defp stream_lines(path) do
    if String.ends_with?(path, ".zst") do
      zstd_lines(path)
    else
      File.stream!(path, :line)
    end
  end

  defp zstd_lines(path) do
    unless zstd?() do
      raise ArgumentError, "reading #{path} needs :zstd, which ships with OTP 28 and later"
    end

    Stream.resource(
      fn -> open_zstd(path) end,
      &next_chunk/1,
      &close_zstd/1
    )
  end

  defp open_zstd(path) do
    case File.open(path, [:read, :binary, :raw]) do
      {:ok, io} ->
        {:ok, context} = zstd().context(:decompress)
        {io, context, ""}

      {:error, reason} ->
        raise File.Error, reason: reason, action: "open", path: path
    end
  end

  defp next_chunk({:done, _context} = state), do: {:halt, state}

  defp next_chunk({io, context, carry}) do
    case IO.binread(io, @chunk_bytes) do
      data when is_binary(data) ->
        output = decompress(context, data)
        {lines, carry} = split_lines(carry <> output)
        {lines, {io, context, carry}}

      :eof ->
        {:done, output} = zstd().finish(context, "")
        rest = carry <> IO.iodata_to_binary(output)
        File.close(io)
        {if(rest == "", do: [], else: String.split(rest, "\n", trim: true)), {:done, context}}
    end
  end

  defp decompress(context, data) do
    case zstd().stream(context, data) do
      {:continue, output} ->
        IO.iodata_to_binary(output)

      {:continue, remainder, output} ->
        IO.iodata_to_binary(output) <> decompress(context, remainder)
    end
  end

  defp split_lines(buffer) do
    parts = String.split(buffer, "\n")
    {Enum.drop(parts, -1), List.last(parts)}
  end

  defp close_zstd({:done, context}), do: zstd().close(context)

  defp close_zstd({io, context, _carry}) do
    File.close(io)
    zstd().close(context)
  end

  defp decode_line(line) do
    case Jason.decode(line) do
      {:ok, %{"type" => type, "payload" => payload} = decoded} when is_binary(type) ->
        [
          %{
            timestamp: decoded["timestamp"],
            type: type,
            payload: payload,
            ordinal: decoded["ordinal"]
          }
        ]

      {:ok, decoded} ->
        timestamp = if is_map(decoded), do: decoded["timestamp"]
        [%{timestamp: timestamp, type: nil, payload: decoded, ordinal: nil}]

      {:error, _} ->
        []
    end
  end

  defp zstd?, do: Log.zstd?()
  defp zstd, do: Log.zstd()

  # --- Listing ---

  defp rollout_paths(history, archived, patterns \\ ["rollout-*.jsonl*"]) do
    active = Path.join([history.root, "sessions", "*", "*", "*"])
    archive = Path.join(history.root, "archived_sessions")

    dirs =
      case archived do
        false -> [active]
        true -> [archive]
        :all -> [active, archive]
      end

    for dir <- dirs, pattern <- patterns, path <- Path.wildcard(Path.join(dir, pattern)), do: path
  end

  defp summary(path) do
    with {:ok, stamp, id, rollout_id, zst} <- parse_name(Path.basename(path)),
         {:ok, %File.Stat{type: :regular, size: size, mtime: mtime}} <-
           File.stat(path, time: :posix) do
      [
        %SessionSummary{
          id: id,
          rollout_id: rollout_id,
          path: path,
          started_at: started_at(stamp),
          archived?: Path.basename(Path.dirname(path)) == "archived_sessions",
          compressed?: zst != "",
          size_bytes: size,
          modified_at: DateTime.from_unix!(mtime)
        }
      ]
    else
      _ -> []
    end
  end

  defp parse_name(name) do
    case Regex.named_captures(@name, name) do
      %{"stamp" => stamp, "id" => id, "rollout" => rollout, "zst" => zst} ->
        {:ok, stamp, id, if(rollout == "", do: nil, else: rollout), zst}

      nil ->
        :error
    end
  end

  defp started_at(
         <<date::binary-size(10), "T", h::binary-size(2), "-", m::binary-size(2), "-",
           s::binary-size(2)>>
       ) do
    case NaiveDateTime.from_iso8601("#{date}T#{h}:#{m}:#{s}") do
      {:ok, time} -> time
      {:error, _} -> nil
    end
  end

  # One entry per rollout and location: a plain file sorts before its .zst
  # twin. A reverted thread's rollouts differ in `rollout_id`, so each stays.
  defp dedupe(summaries) do
    summaries
    |> Enum.sort_by(&{&1.id, &1.rollout_id || "", &1.archived?, &1.compressed?})
    |> Enum.uniq_by(&{&1.id, &1.rollout_id, &1.archived?})
  end

  # The order lookups choose in: active before archived, then newest first
  # as list_sessions/2 sorts (a stable sort keeps that within each group).
  defp preferred(summaries) do
    summaries
    |> sort(:recency_desc)
    |> Enum.sort_by(& &1.archived?)
  end

  defp filter_time(summaries, nil, _keep?), do: summaries

  defp filter_time(summaries, %NaiveDateTime{} = bound, keep?) do
    Enum.filter(summaries, &(&1.started_at && keep?.(&1.started_at, bound)))
  end

  defp filter_time(_summaries, bound, _keep?),
    do: raise(ArgumentError, ":after and :before take a NaiveDateTime, got: #{inspect(bound)}")

  defp sort(summaries, :recency_desc),
    do: Enum.sort_by(summaries, &sort_key/1, :desc)

  defp sort(summaries, :recency_asc), do: Enum.sort_by(summaries, &sort_key/1, :asc)

  defp sort(_summaries, other),
    do:
      raise(ArgumentError, ":sort must be :recency_desc or :recency_asc, got: #{inspect(other)}")

  # A reverted rollout (with a rollout id) sorts after the plain one of the
  # same thread and time, so newest first puts it first, as the Rust crate's
  # path order does.
  defp sort_key(%SessionSummary{started_at: nil, id: id, rollout_id: rollout_id}),
    do: {0, "", id, rollout_id || ""}

  defp sort_key(%SessionSummary{started_at: time, id: id, rollout_id: rollout_id}),
    do: {1, NaiveDateTime.to_iso8601(time), id, rollout_id || ""}

  defp filter_cwd(summaries, nil), do: summaries

  defp filter_cwd(summaries, dir) when is_binary(dir),
    do: Stream.filter(summaries, &ran_in?(&1, dir))

  defp filter_cwd(_summaries, dir),
    do: raise(ArgumentError, ":cwd must be a string path, got: #{inspect(dir)}")

  defp ran_in?(%SessionSummary{compressed?: compressed?, path: path}, dir) do
    if compressed? and not zstd?(), do: false, else: recorded_cwd(path) == dir
  end

  # The first non-blank line's `cwd`, from its payload when it has one,
  # decoded lossily so that an invalid byte elsewhere in the line does not
  # hide it. Reading is best effort: a file that moved, cannot be read or
  # fails to decompress records nothing, whichever way the failure is raised.
  defp recorded_cwd(path) do
    path
    |> stream_lines()
    |> Enum.find(&(String.trim(&1) != ""))
    |> case do
      nil ->
        nil

      line ->
        case Jason.decode(String.replace_invalid(line)) do
          {:ok, %{"payload" => payload}} -> cwd_of(payload)
          {:ok, decoded} -> cwd_of(decoded)
          {:error, _} -> nil
        end
    end
  catch
    _kind, _reason -> nil
  end

  defp cwd_of(%{"cwd" => cwd}) when is_binary(cwd), do: cwd
  defp cwd_of(_), do: nil

  defp limit(summaries, nil), do: Enum.to_list(summaries)

  defp limit(summaries, n) when is_integer(n) and n > 0, do: Enum.take(summaries, n)

  defp limit(_summaries, n),
    do: raise(ArgumentError, ":limit must be a positive integer, got: #{inspect(n)}")

  # Ids are matched inside a wildcard, so refuse glob characters and paths.
  defp valid_id?(id), do: id != "" and not String.contains?(id, ["/", "*", "?", "[", "{", "\\"])
end
