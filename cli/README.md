# codexw (spike)

An escript front end for `codex_wrapper`, built with [cheer](https://hex.pm/packages/cheer).
It lives in its own Mix project so the library keeps its runtime deps.
Spike status: not released and not part of CI.

## Build

```sh
cd cli
mix deps.get
mix escript.build      # ./codexw (needs Erlang/OTP on the machine)
mix test
```

## Commands

| Command | What it does |
|---|---|
| `codexw exec [PROMPT...]` (`e`, `ask`) | One prompt via `codex exec --json`; prints agent messages, footer (thread, tokens) on stderr. Reads stdin when no prompt or `-`. |
| `codexw exec -r REF ...` | `codex exec resume` by id, prefix, or `latest` |
| `codexw exec -t` / `--json` | Show commands/file changes/MCP calls on stderr / pass events through as NDJSON |
| `codexw last [REF] [-a]` | Final answer (default: latest session started in this directory) |
| `codexw sessions list [--here] [--archived] [-n N] [--json]` | Recent rollouts with `session_meta.cwd` |
| `codexw sessions show [REF] [-t] [--raw]` | Render a rollout (skips injected `<...>` context and developer messages) |
| `codexw sessions follow [REF] [--until-turn-end] [--idle-timeout S] [--json]` | Tail a rollout as codex writes it |
| `codexw sessions path [REF]` | Rollout file path |
| `codexw version` | `codex --version` |
| `codexw completion SHELL` | bash / zsh / fish / powershell |

`REF` is a full thread id, a unique prefix, or `latest`. Global options:
`--codex-bin` (`CODEX_CLI`), `--codex-home` (`CODEX_HOME`). Exit codes: `0`
ok, `1` failed (turn failed, error event, not found), `2` usage error.

## Checked

| Check | Result |
|---|---|
| `mix test` (Cheer.Test, fake `codex`, Rust 0.167.0 rollout fixture) | 11 tests, 0 failures |
| `mix compile --warnings-as-errors` | clean |
| Real `codex` | not run (not installed in the spike environment) |

## Findings

- **No public keyword entry point for a streamed resume.** `CodexWrapper.stream/2`
  covers new threads only, and `CodexWrapper.Options` is private, so
  `exec -r` builds `ExecResume` by hand. A `resume:` option on `stream/2` (or
  `stream_resume/3`) would fix that.
- **Follow now uses the library.** `codexw sessions follow` is a thin
  wrapper over `CodexWrapper.History.follow/2` (Rust parity: `read_from` /
  `Position`), which handles partial lines, truncated or replaced logs,
  and a rollout that codex compresses while it is followed. `record/1`
  would still replace `Codexw.Render`'s payload matching.
- **No cwd filter in `History`.** "Latest here" and `list --here` read
  each candidate's `session_meta` line (the Rust crate's `SessionQuery::cwd`
  does the same).
- After `turn.failed`, the stream also yields `%StreamError{reason:
  {:exit_status, 1}}`; the CLI reports the turn's message rather than the
  exit status.
- Reverted rollout names (`<thread>_<rollout>`) give a combined `id`
  (codex-wrapper#195 not ported), so prefix matching uses that combined id.
