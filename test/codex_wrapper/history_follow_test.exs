defmodule CodexWrapper.HistoryFollowTest do
  # Ported from the Rust crate's history.rs follow tests.
  use ExUnit.Case, async: true

  alias CodexWrapper.History
  alias CodexWrapper.History.Position

  @moduletag :tmp_dir

  @modern [
    ~s({"timestamp":"2026-08-06T10:11:24Z","type":"session_meta","payload":{"session_id":"019fd80e-eb27-70e3-ad2e-ed939930901a","id":"019fd80e-eb27-70e3-ad2e-ed939930901a","timestamp":"2026-08-06T10:11:24Z","cwd":"/repo","originator":"codex_cli_rs","cli_version":"0.145.0","source":"cli","git":{"commit_hash":"abc123","branch":"main","repository_url":"git@example.com:o/r.git"}}}),
    ~s({"timestamp":"2026-08-06T10:11:25Z","type":"turn_context","payload":{"model":"gpt-5.6-sol","cwd":"/repo"}}),
    ~s({"timestamp":"2026-08-06T10:11:30Z","type":"event_msg","payload":{"type":"agent_message","message":"hello"}}),
    ~s({"timestamp":"2026-08-06T10:11:31Z","type":"response_item","payload":{"type":"message","role":"assistant"}})
  ]

  setup %{tmp_dir: dir}, do: %{path: Path.join(dir, "log.jsonl")}

  defp write(path, lines), do: File.write!(path, Enum.map(lines, &[&1, "\n"]))

  # Every entry of @modern with the offset of its line.
  defp modern_entries do
    {entries, _} =
      Enum.map_reduce(@modern, 0, fn line, offset ->
        {:ok, entry} = History.parse_line(line)
        {{offset, entry}, offset + byte_size(line) + 1}
      end)

    entries
  end

  defp follow(path, position) do
    assert {:ok, {:appended, entries, next}} = History.read_from(path, position)
    {entries, next}
  end

  defp chunk(path, position, max_bytes \\ nil) do
    assert {:ok, {:appended, records, next}} =
             History.read_chunk(path, position, max_bytes: max_bytes)

    {Enum.map(records, &{&1.offset, &1.entry}), next}
  end

  defp types(entries), do: Enum.map(entries, & &1.type)

  describe "read_from/2" do
    test "continues after the last complete line", %{path: path} do
      write(path, Enum.take(@modern, 2))
      {entries, position} = follow(path, %Position{})
      assert length(entries) == 2
      assert position.offset == File.stat!(path).size

      # Cut inside a character, as a write in progress can be.
      line = ~s({"type":"event_msg","payload":{"type":"user_message","message":"é"}})
      [before, _] = :binary.split(line, "é")
      cut = byte_size(before) + 1
      File.write!(path, binary_part(line, 0, cut), [:append])
      assert follow(path, position) == {[], position}

      File.write!(path, [binary_part(line, cut, byte_size(line) - cut), "\n"], [:append])
      {:ok, saved} = position |> Jason.encode!() |> Jason.decode!() |> Position.from_map()
      assert {[%{payload: %{"message" => "é"}}], _} = follow(path, saved)
    end

    test "reports a truncated or replaced log", %{path: path} do
      write(path, @modern)
      {_, position} = follow(path, %Position{})

      File.write!(path, String.replace(File.read!(path), "019fd80e", "019fd80f"))
      assert {:ok, :replaced} = History.read_from(path, position), "same length, another session"

      File.write!(path, hd(@modern))
      assert {:ok, :truncated} = History.read_from(path, position)
    end

    test "a missing log is a read error", %{path: path} do
      assert {:error, {:read, :enoent}} = History.read_from(path)
      assert {:error, {:read, :enoent}} = Position.at_offset(path, 0)
      assert {:error, {:read, :enoent}} = Position.before_end(path <> ".zst", 0)
    end

    test "an invalid byte does not lose the entry", %{path: path} do
      prompt = ~s({"type":"event_msg","payload":{"type":"user_message","message":"a\xFFb"}})
      contents = IO.iodata_to_binary([hd(@modern), "\n", prompt, "\n", prompt, "\n"])
      File.write!(path, contents)

      {records, position} = chunk(path, %Position{})
      texts = for {_, %{payload: %{"message" => text}}} <- records, do: text
      assert texts == ["a�b", "a�b"]

      # Offsets count the bytes in the file.
      first = byte_size(hd(@modern)) + 1
      assert Enum.map(records, &elem(&1, 0)) == [0, first, first + byte_size(prompt) + 1]
      assert position.offset == byte_size(contents)
    end

    # Positions are saved, so the encoding and fingerprint must not change.
    test "the saved form is stable", %{path: path} do
      File.write!(path, "\n")
      {[], position} = follow(path, %Position{})

      assert Jason.decode!(Jason.encode!(position)) == %{
               "offset" => 1,
               "fingerprint" => 600_243_221_914_207_573
             }

      assert Position.from_map(%{"offset" => 1}) == :error
    end
  end

  describe "Position" do
    test "starts at the first entry after a place", %{path: path} do
      write(path, @modern)
      size = File.stat!(path).size
      all = modern_entries()

      for offset <- 0..size do
        expected = Enum.filter(all, fn {at, _} -> at >= offset end)
        {:ok, position} = Position.at_offset(path, offset)
        assert position.offset == offset
        assert Position.before_end(path, size - offset) == {:ok, position}
        {entries, next} = chunk(path, position)
        assert entries == expected, "from #{offset}"
        assert next.offset == size
        assert length(elem(follow(path, position), 0)) == length(expected)
      end

      assert Position.before_end(path, size + 1) == {:ok, %Position{}}
    end

    test "an incomplete entry is skipped from a place inside it", %{path: path} do
      File.write!(path, [hd(@modern), "\n", binary_part(Enum.at(@modern, 1), 0, 20)])
      {:ok, position} = Position.before_end(path, 5)
      assert chunk(path, position) == {[], position}

      write(path, @modern)
      assert elem(chunk(path, position), 0) == Enum.drop(modern_entries(), 2)
    end

    test "a place past the end is not in the log", %{path: path} do
      write(path, Enum.take(@modern, 1))
      {:ok, position} = Position.at_offset(path, File.stat!(path).size + 1)
      assert {:ok, :truncated} = History.read_chunk(path, position)
      write(path, @modern)
      assert {:ok, :replaced} = History.read_chunk(path, position)
    end
  end

  describe "read_chunk/3" do
    test "counts physical bytes across mixed line endings and skipped lines", %{path: path} do
      [first, second, third | _] = @modern
      prefix = first <> "\r\ninvalid\r\n\n"
      pair = prefix <> second <> "\n"
      contents = pair <> third <> "\r\n"
      File.write!(path, contents)

      {all, last} = chunk(path, %Position{})
      assert Enum.map(all, &elem(&1, 0)) == [0, byte_size(prefix), byte_size(pair)]
      assert last.offset == byte_size(contents)
      assert chunk(path, last) == {[], last}

      assert elem(chunk(path, %Position{}, byte_size(pair) - 1), 0) == Enum.take(all, 1)
      {two, next} = chunk(path, %Position{}, byte_size(pair))
      assert two == Enum.take(all, 2)
      assert next.offset == byte_size(pair)
      assert chunk(path, next) == {Enum.drop(all, 2), last}

      for offset <- [1, byte_size(first), byte_size(first) + 1] do
        {:ok, inside} = Position.at_offset(path, offset)
        assert chunk(path, inside) == {tl(all), last}
      end
    end

    test "a split CRLF stays pending until the newline arrives", %{path: path} do
      [first, second | _] = @modern
      File.write!(path, [first, "\r\n", second, "\r"])
      {[entry], saved} = follow(path, %Position{})
      assert entry.type == "session_meta"
      assert saved.offset == byte_size(first) + 2
      assert follow(path, saved) == {[], saved}

      File.write!(path, "\n", [:append])
      assert {[%{type: "turn_context"}], last} = follow(path, saved)
      assert last.offset == File.stat!(path).size
      assert follow(path, last) == {[], last}
    end

    test "a limited read returns at least one entry", %{path: path} do
      # A line that will not parse is not an entry.
      write(path, ["not json" | @modern])
      size = File.stat!(path).size
      {all, _} = chunk(path, %Position{})
      assert length(all) == length(@modern)

      for max_bytes <- 0..size do
        {read, position} = read_all(path, max_bytes)
        assert read == all, "limit #{max_bytes}"
        assert position.offset == size
      end

      # Exactly two entries fit, and one byte less leaves the second.
      {two, _} = Enum.at(all, 2)
      assert elem(chunk(path, %Position{}, two), 0) == Enum.take(all, 2)
      assert elem(chunk(path, %Position{}, two - 1), 0) == Enum.take(all, 1)
    end
  end

  defp read_all(path, max_bytes, position \\ %Position{}, acc \\ []) do
    case chunk(path, position, max_bytes) do
      {[], _} ->
        {acc, position}

      {entries, next} ->
        assert length(entries) == 1 or next.offset - position.offset <= max_bytes
        read_all(path, max_bytes, next, acc ++ entries)
    end
  end

  if Code.ensure_loaded?(:zstd) do
    defp compress(path) do
      zstd = String.to_existing_atom("zstd")
      File.write!(path <> ".zst", zstd.compress(File.read!(path)))
      File.rm!(path)
    end

    describe "compressed logs" do
      test "CRLF positions and records agree before and after compression", %{path: path} do
        File.write!(path, Enum.map(@modern, &[&1, "\r\n"]))
        {all, last} = chunk(path, %Position{})
        {[_], saved} = chunk(path, %Position{}, 1)
        compress(path)

        assert chunk(path, %Position{}) == {all, last}
        assert chunk(path, saved) == {tl(all), last}
        assert chunk(path, last) == {[], last}
      end

      test "have the same places and no limit", %{path: path} do
        write(path, @modern)
        all = modern_entries()
        {at_offset, _} = Enum.at(all, 1)
        {:ok, at} = Position.at_offset(path, at_offset)
        {:ok, before} = Position.before_end(path, 10)

        compress(path)

        assert Position.at_offset(path, at_offset) == {:ok, at}
        assert Position.before_end(path <> ".zst", 10) == {:ok, before}
        assert elem(chunk(path, at, 1), 0) == Enum.drop(all, 1)
      end

      test "a caller with either path keeps its position", %{path: path} do
        write(path, @modern)
        contents = File.read!(path)
        {_, position} = follow(path, %Position{})

        compress(path)
        assert follow(path, position) == {[], position}
        assert follow(path <> ".zst", position) == {[], position}

        # Restored.
        File.write!(path, contents)
        File.rm!(path <> ".zst")
        assert follow(path <> ".zst", position) == {[], position}
      end

      test "the last line needs no newline", %{path: path} do
        File.write!(path, Enum.join(@modern, "\n"))
        {entries, plain} = chunk(path, %Position{})
        assert entries == Enum.take(modern_entries(), 3)

        compress(path)
        {entries, position} = chunk(path, plain)
        assert entries == Enum.drop(modern_entries(), 3)
        assert chunk(path, position) == {[], position}
      end

      test "several frames are read", %{path: path} do
        zstd = String.to_existing_atom("zstd")
        [a, b | _] = @modern
        File.write!(path <> ".zst", [zstd.compress(a <> "\n"), zstd.compress(b <> "\n")])
        assert {:ok, {:appended, [_, _], _}} = History.read_from(path)
      end
    end
  else
    test "a compressed log needs :zstd", %{path: path} do
      File.write!(path <> ".zst", "not really zstd")
      assert {:error, {:unsupported, :zstd}} = History.read_from(path)
      assert_raise ArgumentError, fn -> path |> History.follow() |> Enum.take(1) end
    end
  end

  describe "follow/2" do
    test "streams appended entries and stops with :until", %{path: path} do
      write(path, Enum.take(@modern, 1))
      [_, turn, msg, item] = @modern

      task =
        Task.async(fn ->
          path
          |> History.follow(interval: 10, until: &(&1.type == "event_msg"))
          |> Enum.to_list()
        end)

      Process.sleep(50)
      write_append(path, [turn])
      write_append(path, [msg, item])
      assert types(Task.await(task)) == ["turn_context", "event_msg"]
    end

    test "from: :start and idle_timeout", %{path: path} do
      write(path, @modern)

      entries =
        path |> History.follow(from: :start, interval: 10, idle_timeout: 30) |> Enum.to_list()

      assert length(entries) == 4
    end

    test "on_reset: :emit reports a replaced log and reads it again", %{path: path} do
      write(path, @modern)
      {_, position} = follow(path, %Position{})
      File.write!(path, String.replace(File.read!(path), "019fd80e", "019fd80f"))

      items =
        path
        |> History.follow(from: position, interval: 10, idle_timeout: 30, on_reset: :emit)
        |> Enum.to_list()

      assert [{:reset, :replaced} | entries] = items
      assert length(entries) == 4
    end

    test "on_reset: :halt ends the stream", %{path: path} do
      write(path, @modern)
      {_, position} = follow(path, %Position{})
      File.write!(path, "")
      assert [] == path |> History.follow(from: position, on_reset: :halt) |> Enum.to_list()
    end

    test "raises when the log is missing", %{path: path} do
      assert_raise File.Error, fn -> path |> History.follow() |> Enum.take(1) end
    end
  end

  defp write_append(path, lines), do: File.write!(path, Enum.map(lines, &[&1, "\n"]), [:append])
end
