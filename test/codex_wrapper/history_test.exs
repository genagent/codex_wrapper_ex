defmodule CodexWrapper.HistoryTest do
  use ExUnit.Case, async: true

  alias CodexWrapper.History
  alias CodexWrapper.History.{SessionLog, SessionSummary}

  @moduletag :tmp_dir

  @id_a "019b1e96-6935-7a02-a61e-325504b0b001"
  @id_b "019b1e96-6935-7a02-a61e-325504b0b002"
  @id_c "019b1e96-6935-7a02-a61e-325504b0b003"

  defp line(type, payload, extra \\ %{}) do
    Map.merge(
      %{"timestamp" => "2026-11-01T10:00:00.000Z", "type" => type, "payload" => payload},
      extra
    )
    |> Jason.encode!()
  end

  defp rollout(id) do
    [
      line("session_meta", %{"id" => id, "cwd" => "/repo", "cli_version" => "0.165.0"}, %{
        "ordinal" => 0
      }),
      line("event_msg", %{"type" => "user_message", "message" => "hi"}, %{"ordinal" => 1}),
      "not json",
      "",
      line("future_type", %{"anything" => true}),
      Jason.encode!(%{"record_type" => "legacy", "text" => "old"})
    ]
    |> Enum.join("\n")
    |> Kernel.<>("\n")
  end

  defp write(dir, relative, contents) do
    path = Path.join(dir, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, contents)
    path
  end

  describe "home/0 and at/1" do
    test "at/1 expands the root" do
      assert History.root(History.at("relative/dir")) == Path.expand("relative/dir")
    end
  end

  describe "list_sessions/2" do
    setup %{tmp_dir: dir} do
      write(dir, "sessions/2026/11/01/rollout-2026-11-01T09-00-00-#{@id_a}.jsonl", rollout(@id_a))
      write(dir, "sessions/2026/11/02/rollout-2026-11-02T09-00-00-#{@id_b}.jsonl", rollout(@id_b))
      write(dir, "archived_sessions/rollout-2026-10-01T09-00-00-#{@id_c}.jsonl", rollout(@id_c))
      write(dir, "sessions/2026/11/02/not-a-rollout.jsonl", "")
      write(dir, "session_index.jsonl", "")
      %{history: History.at(dir)}
    end

    test "lists active sessions newest first by default", %{history: history} do
      assert {:ok, [%SessionSummary{id: @id_b} = b, %SessionSummary{id: @id_a}]} =
               History.list_sessions(history)

      assert b.started_at == ~N[2026-11-02 09:00:00]
      refute b.archived?
      refute b.compressed?
      assert b.size_bytes == byte_size(rollout(@id_b))
      assert %DateTime{} = b.modified_at
    end

    test "archived: true lists archived only, :all lists both", %{history: history} do
      assert {:ok, [%SessionSummary{id: @id_c, archived?: true}]} =
               History.list_sessions(history, archived: true)

      assert {:ok, sessions} = History.list_sessions(history, archived: :all, sort: :recency_asc)
      assert Enum.map(sessions, & &1.id) == [@id_c, @id_a, @id_b]
    end

    test "filters by start time and limits", %{history: history} do
      assert {:ok, [%{id: @id_b}]} =
               History.list_sessions(history, after: ~N[2026-11-01 09:00:00])

      assert {:ok, [%{id: @id_a}]} =
               History.list_sessions(history, before: ~N[2026-11-02 09:00:00])

      assert {:ok, [%{id: @id_b}]} = History.list_sessions(history, limit: 1)
    end

    test "rejects invalid options", %{history: history} do
      assert_raise ArgumentError, fn -> History.list_sessions(history, archived: :maybe) end
      assert_raise ArgumentError, fn -> History.list_sessions(history, limit: 0) end
      assert_raise ArgumentError, fn -> History.list_sessions(history, sort: :size) end
      assert_raise ArgumentError, fn -> History.list_sessions(history, after: "2026-11-01") end
    end

    test "a missing home lists nothing", %{tmp_dir: dir} do
      assert {:ok, []} =
               History.list_sessions(History.at(Path.join(dir, "missing")), archived: :all)
    end
  end

  describe "read_session/2 on plain rollouts" do
    setup %{tmp_dir: dir} do
      write(dir, "sessions/2026/11/01/rollout-2026-11-01T09-00-00-#{@id_a}.jsonl", rollout(@id_a))
      write(dir, "archived_sessions/rollout-2026-10-01T09-00-00-#{@id_c}.jsonl", rollout(@id_c))
      %{history: History.at(dir)}
    end

    test "returns meta and decoded entries, skipping malformed lines", %{history: history} do
      assert {:ok, %SessionLog{id: @id_a, meta: meta, entries: entries}} =
               History.read_session(history, @id_a)

      assert meta == %{"id" => @id_a, "cwd" => "/repo", "cli_version" => "0.165.0"}

      assert [
               %{type: "session_meta", ordinal: 0, timestamp: "2026-11-01T10:00:00.000Z"},
               %{type: "event_msg", ordinal: 1, payload: %{"type" => "user_message"}},
               %{type: "future_type", ordinal: nil, payload: %{"anything" => true}},
               %{type: nil, payload: %{"record_type" => "legacy", "text" => "old"}}
             ] = Enum.to_list(entries)
    end

    test "entries can be enumerated more than once", %{history: history} do
      {:ok, log} = History.read_session(history, @id_a)
      assert Enum.count(log.entries) == Enum.count(log.entries)
    end

    test "finds archived sessions", %{history: history} do
      assert {:ok, %SessionSummary{archived?: true}} = History.find_session(history, @id_c)
      assert {:ok, %SessionLog{id: @id_c}} = History.read_session(history, @id_c)
    end

    test "an unknown or glob-shaped id is not found", %{history: history} do
      assert {:error, :not_found} = History.read_session(history, @id_b)
      assert {:error, :not_found} = History.find_session(history, "*")
      assert {:error, :not_found} = History.find_session(history, "../#{@id_a}")
    end

    test "a file without session_meta has nil meta", %{tmp_dir: dir, history: history} do
      write(
        dir,
        "sessions/2026/11/03/rollout-2026-11-03T09-00-00-#{@id_b}.jsonl",
        line("event_msg", %{}) <> "\n"
      )

      assert {:ok, %SessionLog{meta: nil}} = History.read_session(history, @id_b)
    end
  end

  defp meta_rollout(id, cwd) do
    line("session_meta", %{"id" => id, "cwd" => cwd}) <> "\n" <> line("event_msg", %{}) <> "\n"
  end

  defp active(dir, day, id, contents) do
    write(dir, "sessions/2026/11/#{day}/rollout-2026-11-#{day}T09-00-00-#{id}.jsonl", contents)
  end

  describe "list_sessions/2 with :cwd" do
    @id_d "019b1e96-6935-7a02-a61e-325504b0b004"
    @id_e "019b1e96-6935-7a02-a61e-325504b0b005"
    @id_f "019b1e96-6935-7a02-a61e-325504b0b006"

    setup %{tmp_dir: dir} do
      active(dir, "01", @id_a, meta_rollout(@id_a, "/repo"))
      active(dir, "02", @id_b, meta_rollout(@id_b, "/other"))
      active(dir, "03", @id_d, meta_rollout(@id_d, "/repo"))
      # An older file without codex's envelope, cwd at the top level.
      active(dir, "04", @id_e, Jason.encode!(%{"id" => @id_e, "cwd" => "/repo"}) <> "\n")
      # No cwd recorded.
      active(dir, "05", @id_f, line("session_meta", %{"id" => @id_f}) <> "\n")

      write(
        dir,
        "archived_sessions/rollout-2026-12-01T09-00-00-#{@id_c}.jsonl",
        meta_rollout(@id_c, "/repo")
      )

      %{history: History.at(dir)}
    end

    test "keeps sessions recorded in the directory, newest first", %{history: history} do
      assert {:ok, sessions} = History.list_sessions(history, cwd: "/repo")
      assert Enum.map(sessions, & &1.id) == [@id_e, @id_d, @id_a]

      assert {:ok, [%{id: @id_b}]} = History.list_sessions(history, cwd: "/other")
      assert {:ok, []} = History.list_sessions(history, cwd: "/nowhere")
    end

    test "composes with the other filters", %{history: history} do
      assert {:ok, [%{id: @id_c}, %{id: @id_e}]} =
               History.list_sessions(history, cwd: "/repo", archived: :all, limit: 2)

      assert {:ok, [%{id: @id_a}, %{id: @id_d}]} =
               History.list_sessions(history,
                 cwd: "/repo",
                 before: ~N[2026-11-04 00:00:00],
                 sort: :recency_asc
               )
    end

    test "compares the path exactly, without normalizing it", %{history: history} do
      for dir <- ["/repo/", "/rep", "/REPO", "repo", "/repo/."] do
        assert {:ok, []} = History.list_sessions(history, cwd: dir)
      end
    end

    test "reads the first non-blank line, decoding invalid bytes lossily", %{
      tmp_dir: dir,
      history: history
    } do
      id = "019b1e96-6935-7a02-a61e-325504b0b007"
      meta = line("session_meta", %{"id" => id, "cwd" => "/blank", "note" => "abc?"})
      meta = String.replace(meta, "abc?", <<"abc", 0xFF>>)
      active(dir, "06", id, "\n  \n" <> meta <> "\n")

      assert {:ok, [%{id: ^id}]} = History.list_sessions(history, cwd: "/blank")
    end

    test "only the first line counts", %{tmp_dir: dir, history: history} do
      id = "019b1e96-6935-7a02-a61e-325504b0b008"
      later = line("turn_context", %{"cwd" => "/later"})
      active(dir, "07", id, "not json\n" <> later <> "\n")

      assert {:ok, []} = History.list_sessions(history, cwd: "/later")
    end

    test "empty, malformed and corrupt compressed files never match", %{
      tmp_dir: dir,
      history: history
    } do
      active(dir, "08", "019b1e96-6935-7a02-a61e-325504b0b009", "")

      write(
        dir,
        "sessions/2026/11/09/rollout-2026-11-09T09-00-00-019b1e96-6935-7a02-a61e-325504b0b010.jsonl.zst",
        "not zstd"
      )

      assert {:ok, sessions} = History.list_sessions(history, cwd: "/repo")
      assert Enum.map(sessions, & &1.id) == [@id_e, @id_d, @id_a]
      assert {:ok, all} = History.list_sessions(history)
      assert length(all) == 7
    end

    test "rejects a non-string :cwd", %{history: history} do
      assert_raise ArgumentError, ~r/:cwd must be a string/, fn ->
        History.list_sessions(history, cwd: :repo)
      end
    end
  end

  describe "latest_session/3" do
    setup %{tmp_dir: dir} do
      active(dir, "01", @id_a, meta_rollout(@id_a, "/repo"))
      active(dir, "02", @id_b, meta_rollout(@id_b, "/repo"))
      active(dir, "03", "019b1e96-6935-7a02-a61e-325504b0b004", meta_rollout("x", "/other"))

      write(
        dir,
        "archived_sessions/rollout-2026-12-01T09-00-00-#{@id_c}.jsonl",
        meta_rollout(@id_c, "/repo")
      )

      %{history: History.at(dir)}
    end

    test "returns the newest session started in the directory", %{history: history} do
      assert {:ok, %SessionSummary{id: @id_b}} = History.latest_session(history, "/repo")
      assert {:error, :not_found} = History.latest_session(history, "/nowhere")
    end

    test "takes the archive and time filters", %{history: history} do
      assert {:ok, %SessionSummary{id: @id_c, archived?: true}} =
               History.latest_session(history, "/repo", archived: :all)

      assert {:ok, %SessionSummary{id: @id_a}} =
               History.latest_session(history, "/repo", before: ~N[2026-11-02 00:00:00])
    end

    test "rejects the options it sets", %{history: history} do
      for opt <- [cwd: "/x", sort: :recency_asc, limit: 3] do
        assert_raise ArgumentError, ~r/latest_session\/3 sets/, fn ->
          History.latest_session(history, "/repo", [opt])
        end
      end
    end
  end

  describe "resolve_session/2" do
    @id_x "7f3c0a11-0000-7000-8000-000000000001"
    @id_short "019b1e96-6935"

    setup %{tmp_dir: dir} do
      active(dir, "01", @id_a, rollout(@id_a))
      active(dir, "02", @id_b, rollout(@id_b))
      active(dir, "03", @id_x, rollout(@id_x))
      write(dir, "archived_sessions/rollout-2026-10-01T09-00-00-#{@id_c}.jsonl", rollout(@id_c))
      %{history: History.at(dir)}
    end

    test "resolves a full id and a unique prefix", %{history: history} do
      assert {:ok, %SessionSummary{id: @id_a}} = History.resolve_session(history, @id_a)
      assert {:ok, %SessionSummary{id: @id_x}} = History.resolve_session(history, "7f3")

      assert {:ok, %SessionSummary{id: @id_b}} =
               History.resolve_session(history, "019b1e96-6935-7a02-a61e-325504b0b002")
    end

    test "searches archived sessions", %{history: history} do
      assert {:ok, %SessionSummary{id: @id_c, archived?: true}} =
               History.resolve_session(history, "019b1e96-6935-7a02-a61e-325504b0b003")

      assert {:ok, %SessionSummary{id: @id_c}} =
               History.resolve_session(history, "019b1e96-6935-7a02-a61e-325504b0b00" <> "3")
    end

    test "an ambiguous prefix lists the matching ids, sorted", %{history: history} do
      assert {:error, {:ambiguous, [@id_a, @id_b, @id_c]}} =
               History.resolve_session(history, "019b")
    end

    test "an exact id wins over longer ids it prefixes", %{tmp_dir: dir, history: history} do
      active(dir, "04", @id_short, rollout(@id_short))

      assert {:ok, %SessionSummary{id: @id_short}} =
               History.resolve_session(history, @id_short)

      assert {:error, {:ambiguous, ids}} = History.resolve_session(history, "019b1e96-693")
      assert ids == Enum.sort([@id_short, @id_a, @id_b, @id_c])
    end

    test "one id in two places is not ambiguous; the active file wins", %{
      tmp_dir: dir,
      history: history
    } do
      write(dir, "archived_sessions/rollout-2026-11-03T09-00-00-#{@id_x}.jsonl", rollout(@id_x))

      assert {:ok, %SessionSummary{id: @id_x, archived?: false}} =
               History.resolve_session(history, "7f")
    end

    test "matches ids only, not timestamps", %{history: history} do
      assert {:error, :not_found} = History.resolve_session(history, "11")
      assert {:error, :not_found} = History.resolve_session(history, "2026")
    end

    test "is case-sensitive and refuses empty and glob-shaped references", %{history: history} do
      for ref <- ["", "*", "019b*", "019b?", "../019b", "7F3", "[0]"] do
        assert {:error, :not_found} = History.resolve_session(history, ref)
      end
    end
  end

  describe "reverted rollouts" do
    # Name format from codex-rs/rollout/src/rollout_file_name.rs (rust-v0.167.0):
    # a reverted thread's rollout carries `_<rollout id>` after the thread id.
    @thread "aaaaaaaa-1111-2222-3333-444444444444"
    @rollout "bbbbbbbb-5555-6666-7777-888888888888"
    @rollout2 "cccccccc-5555-6666-7777-888888888888"

    defp reverted(dir, day, rollout, contents) do
      active(dir, day, "#{@thread}_#{rollout}", contents)
    end

    test "the id is the thread id and the rollout id is kept", %{tmp_dir: dir} do
      path = reverted(dir, "01", @rollout, meta_rollout(@thread, "/repo"))

      assert {:ok, [%SessionSummary{id: @thread, rollout_id: @rollout, path: ^path} = summary]} =
               History.list_sessions(History.at(dir))

      assert summary.started_at == ~N[2026-11-01 09:00:00]
    end

    test "a compressed name is parsed the same; a plain twin is preferred", %{tmp_dir: dir} do
      # Listing reads names only, so the contents need not be zstd.
      name = "rollout-2026-11-01T09-00-00-#{@thread}_#{@rollout}.jsonl"
      zst = write(dir, "sessions/2026/11/01/#{name}.zst", "not zstd")
      history = History.at(dir)

      assert {:ok, [%SessionSummary{id: @thread, rollout_id: @rollout, path: ^zst}]} =
               History.list_sessions(history)

      plain = write(dir, "sessions/2026/11/01/#{name}", rollout(@thread))

      assert {:ok, [%SessionSummary{path: ^plain, compressed?: false}]} =
               History.list_sessions(history)

      assert {:ok, %SessionSummary{path: ^plain}} = History.find_session(history, @thread)
    end

    test "an ordinary name has no rollout id", %{tmp_dir: dir} do
      active(dir, "01", @id_a, rollout(@id_a))

      assert {:ok, [%SessionSummary{id: @id_a, rollout_id: nil}]} =
               History.list_sessions(History.at(dir))
    end

    test "every rollout of a thread is listed, newest first", %{tmp_dir: dir} do
      plain = active(dir, "01", @thread, meta_rollout(@thread, "/repo"))
      first = reverted(dir, "02", @rollout, meta_rollout(@thread, "/repo"))
      second = reverted(dir, "03", @rollout2, meta_rollout(@thread, "/other"))
      history = History.at(dir)

      assert {:ok, sessions} = History.list_sessions(history)
      assert Enum.map(sessions, & &1.path) == [second, first, plain]
      assert Enum.map(sessions, & &1.rollout_id) == [@rollout2, @rollout, nil]

      assert {:ok, sessions} = History.list_sessions(history, cwd: "/repo")
      assert Enum.map(sessions, & &1.path) == [first, plain]
    end

    test "lookups by thread id take the newest rollout", %{tmp_dir: dir} do
      active(dir, "01", @thread, meta_rollout(@thread, "/repo"))
      newest = reverted(dir, "02", @rollout, meta_rollout(@thread, "/repo"))
      history = History.at(dir)

      assert {:ok, %SessionSummary{path: ^newest, rollout_id: @rollout}} =
               History.find_session(history, @thread)

      assert {:ok, %SessionSummary{path: ^newest}} = History.resolve_session(history, @thread)
      assert {:ok, %SessionSummary{path: ^newest}} = History.resolve_session(history, "aaaa")

      assert {:ok, %SessionLog{id: @thread, path: ^newest}} =
               History.read_session(history, @thread)

      assert {:ok, %SessionSummary{path: ^newest}} = History.latest_session(history, "/repo")
    end

    test "the newest rollout wins whichever name it has", %{tmp_dir: dir} do
      reverted(dir, "01", @rollout, meta_rollout(@thread, "/repo"))
      newest = active(dir, "02", @thread, meta_rollout(@thread, "/repo"))
      history = History.at(dir)

      assert {:ok, %SessionSummary{path: ^newest, rollout_id: nil}} =
               History.find_session(history, @thread)

      assert {:ok, %SessionSummary{path: ^newest}} = History.resolve_session(history, "aaaa")
      assert {:ok, %SessionSummary{path: ^newest}} = History.latest_session(history, "/repo")
    end

    test "with the same timestamp, the reverted rollout wins", %{tmp_dir: dir} do
      plain = active(dir, "01", @thread, meta_rollout(@thread, "/repo"))
      revert = reverted(dir, "01", @rollout, meta_rollout(@thread, "/repo"))
      history = History.at(dir)

      assert {:ok, %SessionSummary{path: ^revert}} = History.find_session(history, @thread)
      assert {:ok, %SessionSummary{path: ^revert}} = History.latest_session(history, "/repo")

      assert {:ok, [%{path: ^plain}, %{path: ^revert}]} =
               History.list_sessions(history, sort: :recency_asc)
    end

    test "an active rollout wins over a newer archived one", %{tmp_dir: dir} do
      plain = active(dir, "01", @thread, meta_rollout(@thread, "/repo"))

      write(
        dir,
        "archived_sessions/rollout-2026-12-01T09-00-00-#{@thread}_#{@rollout}.jsonl",
        meta_rollout(@thread, "/repo")
      )

      history = History.at(dir)

      assert {:ok, %SessionSummary{path: ^plain, archived?: false}} =
               History.find_session(history, @thread)

      assert {:ok, %SessionSummary{path: ^plain}} = History.resolve_session(history, "aaaa")
    end

    test "a thread's rollouts are one match, not an ambiguous prefix", %{tmp_dir: dir} do
      active(dir, "01", @thread, rollout(@thread))
      reverted(dir, "02", @rollout, rollout(@thread))
      active(dir, "03", "aaaaaaaa-9999-2222-3333-444444444444", rollout("other"))
      history = History.at(dir)

      assert {:ok, %SessionSummary{id: @thread, rollout_id: @rollout}} =
               History.resolve_session(history, "aaaaaaaa-1")

      assert {:error, {:ambiguous, [@thread, "aaaaaaaa-9999-2222-3333-444444444444"]}} =
               History.resolve_session(history, "aaaaaaaa")
    end

    test "the rollout id is not a session id", %{tmp_dir: dir} do
      reverted(dir, "01", @rollout, rollout(@thread))
      history = History.at(dir)

      for ref <- [@rollout, "bbbb", "#{@thread}_#{@rollout}"] do
        assert {:error, :not_found} = History.find_session(history, ref)
        assert {:error, :not_found} = History.resolve_session(history, ref)
      end
    end

    test "a name with an empty thread or rollout id is not a rollout", %{tmp_dir: dir} do
      active(dir, "01", "_#{@rollout}", rollout(@thread))
      active(dir, "02", "#{@thread}_", rollout(@thread))

      assert {:ok, []} = History.list_sessions(History.at(dir))
    end
  end

  if Code.ensure_loaded?(:zstd) do
    # :zstd exists on OTP 28 and later; resolved at run time for OTP 27 builds.
    defp compress(contents),
      do: IO.iodata_to_binary(String.to_existing_atom("zstd").compress(contents))

    describe "compressed rollouts" do
      setup %{tmp_dir: dir} do
        write(
          dir,
          "sessions/2026/11/01/rollout-2026-11-01T09-00-00-#{@id_a}.jsonl.zst",
          compress(rollout(@id_a))
        )

        write(
          dir,
          "archived_sessions/rollout-2026-10-01T09-00-00-#{@id_c}.jsonl.zst",
          compress(rollout(@id_c))
        )

        %{history: History.at(dir)}
      end

      test "are listed and read like plain ones", %{history: history} do
        assert {:ok, [%SessionSummary{id: @id_a, compressed?: true}]} =
                 History.list_sessions(history)

        assert {:ok, %SessionLog{meta: %{"id" => @id_c}, entries: entries}} =
                 History.read_session(history, @id_c)

        assert Enum.map(entries, & &1.type) == ["session_meta", "event_msg", "future_type", nil]
      end

      test "a session in both forms is listed once, preferring the plain file", %{
        tmp_dir: dir,
        history: history
      } do
        plain =
          write(
            dir,
            "sessions/2026/11/01/rollout-2026-11-01T09-00-00-#{@id_a}.jsonl",
            rollout(@id_a)
          )

        assert {:ok, [%SessionSummary{path: ^plain, compressed?: false}]} =
                 History.list_sessions(history)
      end

      test "the cwd filter and latest_session/3 read their metadata", %{history: history} do
        assert {:ok, [%SessionSummary{id: @id_a, compressed?: true}]} =
                 History.list_sessions(history, cwd: "/repo")

        assert {:ok, %SessionSummary{id: @id_c}} =
                 History.latest_session(history, "/repo", archived: true)

        assert {:ok, []} = History.list_sessions(history, cwd: "/other")
      end

      test "resolve_session/2 finds them by prefix", %{history: history} do
        assert {:ok, %SessionSummary{id: @id_c, compressed?: true}} =
                 History.resolve_session(history, "019b1e96-6935-7a02-a61e-325504b0b003")

        assert {:error, {:ambiguous, [@id_a, @id_c]}} = History.resolve_session(history, "019b")
      end

      test "lines split across decompression chunks are rejoined", %{tmp_dir: dir} do
        long = String.duplicate("x", 200_000)

        contents =
          Enum.map_join(1..5, "\n", &line("event_msg", %{"n" => &1, "text" => long})) <> "\n"

        path = write(dir, "big.jsonl.zst", compress(contents))

        assert Enum.map(History.stream_entries(path), & &1.payload["n"]) == [1, 2, 3, 4, 5]
      end

      test "a last line without a newline is kept", %{tmp_dir: dir} do
        path = write(dir, "tail.jsonl.zst", compress(line("a", 1) <> "\n" <> line("b", 2)))
        assert Enum.map(History.stream_entries(path), & &1.type) == ["a", "b"]
      end
    end
  end

  unless Code.ensure_loaded?(:zstd) do
    describe "compressed rollouts without :zstd" do
      test "never match a cwd filter, and the listing still works", %{tmp_dir: dir} do
        history = History.at(dir)
        active(dir, "01", @id_a, meta_rollout(@id_a, "/repo"))

        write(
          dir,
          "sessions/2026/11/02/rollout-2026-11-02T09-00-00-#{@id_b}.jsonl.zst",
          "compressed bytes, never opened on OTP 27"
        )

        assert {:ok, [%{id: @id_a}]} = History.list_sessions(history, cwd: "/repo")
        assert {:ok, %{id: @id_a}} = History.latest_session(history, "/repo")

        assert {:ok, [%{id: @id_b, compressed?: true}, %{id: @id_a}]} =
                 History.list_sessions(history)

        assert {:ok, %{id: @id_b}} = History.resolve_session(history, @id_b)
      end
    end
  end

  test "read_session/2 resolves the id when it is called", %{tmp_dir: dir} do
    history = History.at(dir)

    old =
      write(dir, "sessions/2026/11/01/rollout-2026-11-01T09-00-00-#{@id_a}.jsonl", rollout(@id_a))

    {:ok, summary} = History.find_session(history, @id_a)

    File.mkdir_p!(Path.join(dir, "archived_sessions"))
    new = Path.join(dir, "archived_sessions/rollout-2026-11-01T09-00-00-#{@id_a}.jsonl")
    File.rename!(old, new)

    assert summary.path == old
    assert {:ok, %SessionLog{path: ^new}} = History.read_session(history, @id_a)
  end
end
