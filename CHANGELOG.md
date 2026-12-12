# Changelog

## Unreleased

### Breaking Changes

* Child processes now scrub inherited release boot variables and release PATH entries when `RELEASE_ROOT` is set. Set `release_env: :inherit` to opt out. Explicit `Config.env` values apply after the scrub, with release entries still removed from an explicit PATH. Custom runners must honor `{name, false}` entries in `opts[:env]` by removing those variables from the inherited environment on every implemented execution callback.
* Prompt commands now pass `-` in argv and deliver prompt bytes through stdin by default. Custom runners must deliver `opts[:stdin]` and EOF, or callers must select `prompt_input: :argv`.

### Features

* Add `CodexWrapper.DuplexSession`, a long-lived `codex app-server` session (JSON-RPC over stdio) with approval callbacks, deferred server requests, `steer/3`, `interrupt/2`, subscriber events and thread resume, plus `DuplexSession.Adapter.Test` for tests without the CLI.
* Add `CodexWrapper.ChildEnv.release_scrub/1` and `normalize/3` for building child environments from a supplied parent environment.
* Add `CodexWrapper.History.read_from/2`, `read_chunk/3`, `follow/2`, `parse_line/1` and `CodexWrapper.History.Position` for following a running rollout, plain or `.jsonl.zst`.
* Add `Exec.extra_args/2` and `ExecResume.extra_args/2`, and an `:extra_args` keyword option, to append raw argv elements after the generated options and before the prompt (Rust parity).
* Add a `resume:` option (a thread id or `:last`) to `CodexWrapper.exec/2`, `exec_json/2` and `stream/2`, which runs `codex exec resume`; a resumed stream yields the same events and `StreamError` as a new one.
* Add session lookups to `CodexWrapper.History`: a `cwd:` filter on `list_sessions/2` (Rust parity with `SessionQuery::cwd`), `latest_session/3` for the newest session started in a directory, and `resolve_session/2` for a full thread id or a unique prefix (`{:error, {:ambiguous, ids}}` when it matches more than one).
* Add `CodexWrapper.History.Entry.record/1`, which types a rollout entry as a prompt, message, tool call or result, turn start, context, completion or abort, or session metadata (Rust parity with `SessionRecord`), and `CodexWrapper.History.lines/2` with `CodexWrapper.History.Line`, which reads a rollout one line at a time as written, from an offset or `{:before_end, bytes}`, with `:max_line_bytes`, plain or `.jsonl.zst` (Rust parity with `Lines`). Add `CodexWrapper.History.compressed?/1`.

### Bug Fixes

* Port startup failures now return `{:error, {:spawn, reason}}` instead of raising. Streaming consumers receive a `CodexWrapper.StreamError` item.
* `CodexWrapper.History` takes the thread id from a reverted thread's rollout name (`rollout-<timestamp>-<thread id>_<rollout id>.jsonl`), as the Rust crate does: `SessionSummary.id` is the thread id and the new `SessionSummary.rollout_id` holds the rest (`nil` for an ordinary name). Each rollout of a thread is listed; `find_session/2`, `resolve_session/2` and `read_session/2` take an active file first, then the newest.

## [0.13.0](https://github.com/genagent/codex_wrapper_ex/compare/v0.12.1...v0.13.0) (2026-12-10)


### Features

* add DuplexSession over codex app-server ([#206](https://github.com/genagent/codex_wrapper_ex/issues/206)) ([81e31d8](https://github.com/genagent/codex_wrapper_ex/commit/81e31d8632ed52ac1e1192eac238f786c4cf6b9f))

## [0.12.1](https://github.com/genagent/codex_wrapper_ex/compare/v0.12.0...v0.12.1) (2026-12-09)


### Bug Fixes

* **history:** preserve byte offsets across CRLF rollout records ([#203](https://github.com/genagent/codex_wrapper_ex/issues/203)) ([21d890e](https://github.com/genagent/codex_wrapper_ex/commit/21d890e15346adce3c85160ebdadf00eaa497978)), closes [#202](https://github.com/genagent/codex_wrapper_ex/issues/202)

## [0.12.0](https://github.com/genagent/codex_wrapper_ex/compare/v0.11.0...v0.12.0) (2026-12-09)


### Features

* **history:** typed records and a public line reader ([#198](https://github.com/genagent/codex_wrapper_ex/issues/198)) ([a9f6a74](https://github.com/genagent/codex_wrapper_ex/commit/a9f6a742f95b8bee41dfc741c3a547c9efa7be4b))


### Bug Fixes

* **history:** take the thread id from reverted rollout names ([#197](https://github.com/genagent/codex_wrapper_ex/issues/197)) ([dc510f7](https://github.com/genagent/codex_wrapper_ex/commit/dc510f750e9c888c03f893951b611a6e05693159))

## [0.11.0](https://github.com/genagent/codex_wrapper_ex/compare/v0.10.0...v0.11.0) (2026-12-09)


### ⚠ BREAKING CHANGES

* Commands.Queue raises ArgumentError for model, sandbox, local_provider, add_dir, oss, approve_for_me and both dangerous-bypass options (false is still accepted). remote_auth_token_env accepts only names listed in `config :codex_wrapper, remote_auth_token_envs: [...]` (empty by default), so a token can never reach argv.

### Features

* **exec:** extra_args on Exec and ExecResume ([#193](https://github.com/genagent/codex_wrapper_ex/issues/193)) ([0e13145](https://github.com/genagent/codex_wrapper_ex/commit/0e131450ef13570851e28044b6b38da1f58f4732)), closes [#191](https://github.com/genagent/codex_wrapper_ex/issues/191)
* **history:** cwd filter, latest_session/3, resolve_session/2 ([#195](https://github.com/genagent/codex_wrapper_ex/issues/195)) ([f980ad6](https://github.com/genagent/codex_wrapper_ex/commit/f980ad67a820e63a35a5a7b472fe9d4ad2663286))
* **history:** follow API (read_from, read_chunk, follow, Position) ([#189](https://github.com/genagent/codex_wrapper_ex/issues/189)) ([2cd0881](https://github.com/genagent/codex_wrapper_ex/commit/2cd088184a4efa42ca76ece3d047faadc7cb3edc))
* streamed resume through the keyword API ([#194](https://github.com/genagent/codex_wrapper_ex/issues/194)) ([0d2a114](https://github.com/genagent/codex_wrapper_ex/commit/0d2a114e63b624bd2046f2295c4fb323065d4ba6)), closes [#192](https://github.com/genagent/codex_wrapper_ex/issues/192)
* support codex-cli 0.174.0 queue, remote and trust flags ([#185](https://github.com/genagent/codex_wrapper_ex/issues/185)) ([97b3e92](https://github.com/genagent/codex_wrapper_ex/commit/97b3e92c163d5ef634d73994c1249bdab9554262))

## [0.10.0](https://github.com/genagent/codex_wrapper_ex/compare/v0.9.0...v0.10.0) (2026-11-10)


### ⚠ BREAKING CHANGES

* **forcola:** Runner.Forcola requires forcola ~> 0.12. forcola 0.9 and later raise ArgumentError for env values other than binaries, nil or false; CodexWrapper.Config already rejects those.
* **env:** Child processes launched inside an Elixir release, when RELEASE_ROOT is set, now scrub RELEASE_*, BINDIR, ROOTDIR, and release PATH entries by default, as introduced in #170. Set release_env: :inherit to opt out. Custom runners must honour {name, false} entries in opts[:env] by removing those variables from the inherited environment on every implemented execution callback.

### Features

* add typed turn results and session usage totals ([#171](https://github.com/genagent/codex_wrapper_ex/issues/171)) ([508ebca](https://github.com/genagent/codex_wrapper_ex/commit/508ebca46b7af3620db0399a367850a1244574de))
* **commands:** add Commands.Plugin and Commands.Queue ([#179](https://github.com/genagent/codex_wrapper_ex/issues/179)) ([26e203d](https://github.com/genagent/codex_wrapper_ex/commit/26e203d3ff06df2728cdf2ee97b3f01360c3fb92)), closes [#158](https://github.com/genagent/codex_wrapper_ex/issues/158)
* **env:** scrub release variables from child processes ([#170](https://github.com/genagent/codex_wrapper_ex/issues/170)) ([590ef0b](https://github.com/genagent/codex_wrapper_ex/commit/590ef0bffa3795ed47b6bac1f78967cc9320861c))
* **exec:** add approve_for_me, worktree, thread_source and cyber_access_program ([#167](https://github.com/genagent/codex_wrapper_ex/issues/167)) ([b9b9183](https://github.com/genagent/codex_wrapper_ex/commit/b9b9183a14f3daf5a97f38d20ff94a1594797f0f))
* **forcola:** require forcola 0.12 and send SIGINT first on Forcola streams ([#176](https://github.com/genagent/codex_wrapper_ex/issues/176)) ([0c9312a](https://github.com/genagent/codex_wrapper_ex/commit/0c9312a48036c4ad5682aed3e15483f583a3b57e)), closes [#119](https://github.com/genagent/codex_wrapper_ex/issues/119)
* **history:** add CodexWrapper.History for session rollouts, including .jsonl.zst ([#177](https://github.com/genagent/codex_wrapper_ex/issues/177)) ([6e8df52](https://github.com/genagent/codex_wrapper_ex/commit/6e8df5209ebaf687a5253ae9cfb09efa7c445931))
* **retry:** pass failed runs to retry_on (closes [#152](https://github.com/genagent/codex_wrapper_ex/issues/152)) ([#181](https://github.com/genagent/codex_wrapper_ex/issues/181)) ([5e6a652](https://github.com/genagent/codex_wrapper_ex/commit/5e6a652cd4824ab7eff0791563f6f6167b26cb87))
* support exec-level options on ExecResume, ExecFork and Review ([#178](https://github.com/genagent/codex_wrapper_ex/issues/178)) ([a5549d9](https://github.com/genagent/codex_wrapper_ex/commit/a5549d911a9fc8e568a6acc27465b4fbc3bad79d)), closes [#143](https://github.com/genagent/codex_wrapper_ex/issues/143)
* typed builders for reasoning, verbosity, rollout budget and approvals reviewer ([#180](https://github.com/genagent/codex_wrapper_ex/issues/180)) ([1095324](https://github.com/genagent/codex_wrapper_ex/commit/1095324642bbdecf01e87a46739f523fbd675f40)), closes [#146](https://github.com/genagent/codex_wrapper_ex/issues/146)


### Bug Fixes

* cache session usage and clarify turn field scopes ([#173](https://github.com/genagent/codex_wrapper_ex/issues/173)) ([49273c4](https://github.com/genagent/codex_wrapper_ex/commit/49273c43fe79d3707abeeccb819432814250ddfa))
* **env:** route release_env through IEx chat and resume ([#174](https://github.com/genagent/codex_wrapper_ex/issues/174)) ([e40ebed](https://github.com/genagent/codex_wrapper_ex/commit/e40ebede98a3c22408ba15b12d6c14f9db824865))

## [0.9.0](https://github.com/genagent/codex_wrapper_ex/compare/v0.8.1...v0.9.0) (2026-11-01)


### ⚠ BREAKING CHANGES

* deliver prompts on stdin ([#169](https://github.com/genagent/codex_wrapper_ex/issues/169))
* **session:** total_cost/1 returns nil instead of 0.0.
* options that were ignored now raise ArgumentError.

### Features

* add LastMessage to read --output-last-message back ([#168](https://github.com/genagent/codex_wrapper_ex/issues/168)) ([dd5bf0d](https://github.com/genagent/codex_wrapper_ex/commit/dd5bf0dd58ba21b8bb8b8dbf344c9e1ae6b7b0fe))
* deliver prompts on stdin ([#169](https://github.com/genagent/codex_wrapper_ex/issues/169)) ([a8f513f](https://github.com/genagent/codex_wrapper_ex/commit/a8f513f153a63f4a0617efddc2a5807c9ec4b91d))


### Bug Fixes

* **env:** accept nil and false as unset in Config.env on every runner path ([#162](https://github.com/genagent/codex_wrapper_ex/issues/162)) ([f961e05](https://github.com/genagent/codex_wrapper_ex/commit/f961e05dd2b8ddde5a5e1dafac2e8388e227274b))
* map every exec option through one shared mapper ([#160](https://github.com/genagent/codex_wrapper_ex/issues/160)) ([708bd67](https://github.com/genagent/codex_wrapper_ex/commit/708bd67b7f4daa55283d44521bb38b450863fd7e))
* **session:** return failed turns as errors and take the thread id from thread.started ([#164](https://github.com/genagent/codex_wrapper_ex/issues/164)) ([4cbfb6a](https://github.com/genagent/codex_wrapper_ex/commit/4cbfb6ae43de78cf626188ba2f7fbd1d5073598f))
* **session:** return nil from total_cost/1, since codex reports no cost ([#163](https://github.com/genagent/codex_wrapper_ex/issues/163)) ([e99c936](https://github.com/genagent/codex_wrapper_ex/commit/e99c936af21cad8d7823dcb18d18ecd7a3fb752b))
* **stream:** end streams with an error item on a nonzero exit or spawn failure ([#161](https://github.com/genagent/codex_wrapper_ex/issues/161)) ([17e42ec](https://github.com/genagent/codex_wrapper_ex/commit/17e42ec5d266e8c572bf4ce7e5028d9e3227ce51))

## [0.8.1](https://github.com/genagent/codex_wrapper_ex/compare/v0.8.0...v0.8.1) (2026-10-25)


### Bug Fixes

* **forcola:** send SIGINT first on one-shot runs by default ([#139](https://github.com/genagent/codex_wrapper_ex/issues/139)) ([7f472e6](https://github.com/genagent/codex_wrapper_ex/commit/7f472e6c36026dae9700e9396ec0f982c6314074))

## [0.8.0](https://github.com/genagent/codex_wrapper_ex/compare/v0.7.0...v0.8.0) (2026-10-25)


### Features

* add structured output helper ([#136](https://github.com/genagent/codex_wrapper_ex/issues/136)) ([ba2ca84](https://github.com/genagent/codex_wrapper_ex/commit/ba2ca84aacce9d432adf30787e562242447d7cf4))


### Bug Fixes

* **port:** stop the watcher without racing its read ([#138](https://github.com/genagent/codex_wrapper_ex/issues/138)) ([18884ca](https://github.com/genagent/codex_wrapper_ex/commit/18884cae8c405059e1631b1fa9d81af3cb0eace5))

## [0.7.0](https://github.com/genagent/codex_wrapper_ex/compare/v0.6.3...v0.7.0) (2026-10-23)


### Features

* support isolated evidenced execution ([#128](https://github.com/genagent/codex_wrapper_ex/issues/128)) ([7ec53dc](https://github.com/genagent/codex_wrapper_ex/commit/7ec53dc48fed68c3c32d56493d43e7f849ff2e48))

## [0.6.3](https://github.com/genagent/codex_wrapper_ex/compare/v0.6.2...v0.6.3) (2026-10-13)


### Bug Fixes

* **port:** interrupt native processes when their owner closes ([#125](https://github.com/genagent/codex_wrapper_ex/issues/125)) ([dc82463](https://github.com/genagent/codex_wrapper_ex/commit/dc82463c2594495befcfe420e774ef7071df9258))

## [0.6.2](https://github.com/genagent/codex_wrapper_ex/compare/v0.6.1...v0.6.2) (2026-10-13)


### Bug Fixes

* **port:** preserve literal CLI arguments ([#123](https://github.com/genagent/codex_wrapper_ex/issues/123)) ([97d0815](https://github.com/genagent/codex_wrapper_ex/commit/97d0815c001c9dc860390ddaeee2a7d18bbe15d4))

## [0.6.1](https://github.com/genagent/codex_wrapper_ex/compare/v0.6.0...v0.6.1) (2026-10-10)


### Bug Fixes

* route raw commands through the configured runner ([#120](https://github.com/genagent/codex_wrapper_ex/issues/120)) ([b5fea54](https://github.com/genagent/codex_wrapper_ex/commit/b5fea541b3a23917182d0139322189de552f3e05))

## [0.6.0](https://github.com/genagent/codex_wrapper_ex/compare/v0.5.8...v0.6.0) (2026-10-04)


### Features

* observe native thread identity during one-shot execution (closes [#116](https://github.com/genagent/codex_wrapper_ex/issues/116)) ([#117](https://github.com/genagent/codex_wrapper_ex/issues/117)) ([ab84047](https://github.com/genagent/codex_wrapper_ex/commit/ab840476eee3f4faa14957ede3d9c560044efec7))

## [0.5.8](https://github.com/genagent/codex_wrapper_ex/compare/v0.5.7...v0.5.8) (2026-10-03)


### Bug Fixes

* load configured runner before streaming dispatch ([#113](https://github.com/genagent/codex_wrapper_ex/issues/113)) ([65e8e80](https://github.com/genagent/codex_wrapper_ex/commit/65e8e802f8eb80694e35ababe46311cb0276d5cb))
* report oversized Codex JSONL lines ([#115](https://github.com/genagent/codex_wrapper_ex/issues/115)) ([dc141a4](https://github.com/genagent/codex_wrapper_ex/commit/dc141a42085c811aa55b5820a5f1ddfa546abae3))

## [0.5.7](https://github.com/genagent/codex_wrapper_ex/compare/v0.5.6...v0.5.7) (2026-10-03)


### Bug Fixes

* **stream:** drain completed Port output in order ([#111](https://github.com/genagent/codex_wrapper_ex/issues/111)) ([8b6b351](https://github.com/genagent/codex_wrapper_ex/commit/8b6b351e41a6baa98553fbc30e4d7ce3ba612a23))

## [0.5.6](https://github.com/genagent/codex_wrapper_ex/compare/v0.5.5...v0.5.6) (2026-10-03)


### Bug Fixes

* **stream:** report independent idle and turn timeouts ([#109](https://github.com/genagent/codex_wrapper_ex/issues/109)) ([e4852d6](https://github.com/genagent/codex_wrapper_ex/commit/e4852d6afce712c24778c9692684788bb4c46aea))

## [0.5.5](https://github.com/genagent/codex_wrapper_ex/compare/v0.5.4...v0.5.5) (2026-10-02)


### Bug Fixes

* **config:** reject unsupported verbose option ([#107](https://github.com/genagent/codex_wrapper_ex/issues/107)) ([3f1c3fb](https://github.com/genagent/codex_wrapper_ex/commit/3f1c3fbfc46b28937a4eb5c831c5c9c5ee8c93c5))

## [0.5.4](https://github.com/genagent/codex_wrapper_ex/compare/v0.5.3...v0.5.4) (2026-10-02)


### Bug Fixes

* support Forcola 0.4 alongside 0.3.5 ([#105](https://github.com/genagent/codex_wrapper_ex/issues/105)) ([ad0b412](https://github.com/genagent/codex_wrapper_ex/commit/ad0b412ecd8ea3ce4bb4c2a3a6917ec5f688557e))

## [0.5.3](https://github.com/genagent/codex_wrapper_ex/compare/v0.5.2...v0.5.3) (2026-09-30)


### Bug Fixes

* protect CLI positionals and support resume schema ([#103](https://github.com/genagent/codex_wrapper_ex/issues/103)) ([f99454f](https://github.com/genagent/codex_wrapper_ex/commit/f99454ffce5f21cf54bcd287cf47c6c15dc54cdb))

## [0.5.2](https://github.com/genagent/codex_wrapper_ex/compare/v0.5.1...v0.5.2) (2026-09-30)


### Bug Fixes

* accept string env and working directory in Port runner ([#98](https://github.com/genagent/codex_wrapper_ex/issues/98)) ([cfa0ce3](https://github.com/genagent/codex_wrapper_ex/commit/cfa0ce3d0990dad212256a896598cb1639c15107))

## [0.5.1](https://github.com/genagent/codex_wrapper_ex/compare/v0.5.0...v0.5.1) (2026-09-27)


### Bug Fixes

* **deps:** raise forcola floor to ~&gt; 0.3.4 ([#94](https://github.com/genagent/codex_wrapper_ex/issues/94)) ([daee8de](https://github.com/genagent/codex_wrapper_ex/commit/daee8de15116f5420b5012ef99383c3441d73d13))

## [0.5.0](https://github.com/genagent/codex_wrapper_ex/compare/v0.4.0...v0.5.0) (2026-09-24)


### Features

* add a noninteractive exec fork command ([#86](https://github.com/genagent/codex_wrapper_ex/issues/86)) ([01f2674](https://github.com/genagent/codex_wrapper_ex/commit/01f2674b7f34482a9fca10bff6802642bc669e6b))

## [0.4.0](https://github.com/genagent/codex_wrapper_ex/compare/v0.3.0...v0.4.0) (2026-07-29)


### ⚠ BREAKING CHANGES

* the `%Exec{}` `:search` field is now a mode atom (`:cached`, `:indexed`, `:live`, `:disabled`) or nil, where it was a boolean defaulting to false. The emitted argument changes from `--search` to `-c web_search="<mode>"`. `Exec.search/1` is unchanged for callers and now means `web_search="live"`.
* Exec.approval_policy/2 no longer accepts :on_failure, which the Codex CLI dropped along with the --ask-for-approval flag. Valid policies are :untrusted, :on_request and :never. The emitted argument changes from `--ask-for-approval <policy>` to `-c approval_policy="<policy>"`.
* CodexWrapper.Commands.Fork is removed. `codex fork` is an interactive TUI command that cannot be driven non-interactively, so the module never worked against codex-cli 0.14x. Use CodexWrapper.ExecResume to continue a session in place; there is no non-interactive way to branch one.

### Features

* add --profile to the Exec builder ([#73](https://github.com/genagent/codex_wrapper_ex/issues/73)) ([20610f2](https://github.com/genagent/codex_wrapper_ex/commit/20610f2fa2993ce9f17d5f10f27a490bf2baf78c))
* add :telemetry events for exec/stream/review/session lifecycle ([#47](https://github.com/genagent/codex_wrapper_ex/issues/47)) ([514ddb5](https://github.com/genagent/codex_wrapper_ex/commit/514ddb5989138c154ff346a6904d417bdced3be2)), closes [#46](https://github.com/genagent/codex_wrapper_ex/issues/46)
* add Commands.Archive for codex archive, unarchive, and delete ([#78](https://github.com/genagent/codex_wrapper_ex/issues/78)) ([7d562f8](https://github.com/genagent/codex_wrapper_ex/commit/7d562f81b4b6ee1f610838cc05ebb42bfe17f15a))
* add Commands.Doctor for codex doctor ([#76](https://github.com/genagent/codex_wrapper_ex/issues/76)) ([9a8324e](https://github.com/genagent/codex_wrapper_ex/commit/9a8324e87b234e1db0dc979f6ae0b3181e27bf99))
* add config-isolation and trust flags to the exec builders ([#79](https://github.com/genagent/codex_wrapper_ex/issues/79)) ([e52202c](https://github.com/genagent/codex_wrapper_ex/commit/e52202c3dfd0448cefecd53c97f7ea0d0474f469)), closes [#65](https://github.com/genagent/codex_wrapper_ex/issues/65)
* add forcola runner for leak-free one-shot codex execution ([#50](https://github.com/genagent/codex_wrapper_ex/issues/50)) ([732f2de](https://github.com/genagent/codex_wrapper_ex/commit/732f2defbdc44cb73c29fad0cfdb92d90abad0ff))
* add mcp login/logout and OAuth options to Commands.Mcp ([#77](https://github.com/genagent/codex_wrapper_ex/issues/77)) ([8220799](https://github.com/genagent/codex_wrapper_ex/commit/82207992354256acc14ec46fa1e0c1797dd7ca95)), closes [#61](https://github.com/genagent/codex_wrapper_ex/issues/61)
* add output_schema to the Review builder ([#74](https://github.com/genagent/codex_wrapper_ex/issues/74)) ([f29f032](https://github.com/genagent/codex_wrapper_ex/commit/f29f032ebe9be079e7f2459c0fc6e770887c67ad)), closes [#59](https://github.com/genagent/codex_wrapper_ex/issues/59)
* route one-shot execution through a Runner with optional forcola ([#49](https://github.com/genagent/codex_wrapper_ex/issues/49)) ([9a2fdd2](https://github.com/genagent/codex_wrapper_ex/commit/9a2fdd2c723573b4287646b10ac2df3b97e52c2f)), closes [#48](https://github.com/genagent/codex_wrapper_ex/issues/48)
* stream NDJSON through the Runner, with a forcola-backed path ([#82](https://github.com/genagent/codex_wrapper_ex/issues/82)) ([0ca61de](https://github.com/genagent/codex_wrapper_ex/commit/0ca61de29d8ac853cace7b10ce0ce5c3642ff86a))
* support codex login --with-access-token ([#75](https://github.com/genagent/codex_wrapper_ex/issues/75)) ([b9709f2](https://github.com/genagent/codex_wrapper_ex/commit/b9709f2f672ad105968838ca47f4b77001db1c66)), closes [#60](https://github.com/genagent/codex_wrapper_ex/issues/60)


### Bug Fixes

* emit approval_policy as a -c config key, not --ask-for-approval ([#69](https://github.com/genagent/codex_wrapper_ex/issues/69)) ([e8f5bf5](https://github.com/genagent/codex_wrapper_ex/commit/e8f5bf5682a198426d6de2dabcbf5f2f4535bfbd))
* emit sandbox_mode config override on ExecResume and Review ([#81](https://github.com/genagent/codex_wrapper_ex/issues/81)) ([83c8ba4](https://github.com/genagent/codex_wrapper_ex/commit/83c8ba4e9ad15988253782f9b47b9f7c659fa68c)), closes [#80](https://github.com/genagent/codex_wrapper_ex/issues/80)
* emit web search as a -c config key, not --search ([#70](https://github.com/genagent/codex_wrapper_ex/issues/70)) ([439a87d](https://github.com/genagent/codex_wrapper_ex/commit/439a87d18af24a4cecf7f0e53c75d86ac83af564))
* remove Commands.Fork, codex fork is TUI-only ([#68](https://github.com/genagent/codex_wrapper_ex/issues/68)) ([7d0e1ef](https://github.com/genagent/codex_wrapper_ex/commit/7d0e1ef3fa1caceaa643b0e4b264edab40f61ead))
* rewrite Commands.Sandbox for the flat codex sandbox CLI ([#67](https://github.com/genagent/codex_wrapper_ex/issues/67)) ([cdda80c](https://github.com/genagent/codex_wrapper_ex/commit/cdda80cbecdba49c5c74f9b71868dd5402f2552a)), closes [#56](https://github.com/genagent/codex_wrapper_ex/issues/56)
* translate full_auto to --sandbox workspace-write ([#71](https://github.com/genagent/codex_wrapper_ex/issues/71)) ([a26bdec](https://github.com/genagent/codex_wrapper_ex/commit/a26bdec5d1cd7cd1407e439546e734fffab22252)), closes [#55](https://github.com/genagent/codex_wrapper_ex/issues/55)

## [0.3.0](https://github.com/genagent/codex_wrapper_ex/compare/v0.2.3...v0.3.0) (2026-04-11)


### Features

* add Config, Command behaviour, and binary discovery ([bbda01e](https://github.com/genagent/codex_wrapper_ex/commit/bbda01ed8abac909219d1bfcdf800d84abf47697))
* add Config, Command behaviour, and binary discovery closes [#1](https://github.com/genagent/codex_wrapper_ex/issues/1) ([9b56452](https://github.com/genagent/codex_wrapper_ex/commit/9b564521b59c7a233846d3739df7d28cf7e47bc6))
* add Exec command, Result struct, and convenience API ([4468180](https://github.com/genagent/codex_wrapper_ex/commit/4468180d86ca3ff08c4e4b830da38370d435bede))
* add Exec command, Result struct, and convenience API closes [#2](https://github.com/genagent/codex_wrapper_ex/issues/2) ([4a9bc5b](https://github.com/genagent/codex_wrapper_ex/commit/4a9bc5b4794c96ae86cf9adedbad7c3f83c6a391))
* add JsonLineEvent, execute_json/2, and stream/2 ([f42eff8](https://github.com/genagent/codex_wrapper_ex/commit/f42eff88f084158c0780156cd5eb56db447224d0))
* add JsonLineEvent, execute_json/2, and stream/2 closes [#3](https://github.com/genagent/codex_wrapper_ex/issues/3) ([f92cd07](https://github.com/genagent/codex_wrapper_ex/commit/f92cd07a663463fb4db378b29c280d4db34af78b))
* Auth, Version, MCP, and Features commands ([4ed2259](https://github.com/genagent/codex_wrapper_ex/commit/4ed2259f7de0add99584777acf3a248bd41e5609))
* **commands:** add Sandbox, Fork, and Apply commands closes [#13](https://github.com/genagent/codex_wrapper_ex/issues/13) ([#21](https://github.com/genagent/codex_wrapper_ex/issues/21)) ([c6b9948](https://github.com/genagent/codex_wrapper_ex/commit/c6b99484a674af771484cb71d5fa3c14bb386320))
* **completion:** add shell completion script generation closes [#18](https://github.com/genagent/codex_wrapper_ex/issues/18) ([#20](https://github.com/genagent/codex_wrapper_ex/issues/20)) ([2029753](https://github.com/genagent/codex_wrapper_ex/commit/2029753e2eefb950c0bcb741995fbe2b4c2630db))
* **mcp_server:** add McpServer command for codex mcp-server closes [#14](https://github.com/genagent/codex_wrapper_ex/issues/14) ([#22](https://github.com/genagent/codex_wrapper_ex/issues/22)) ([bb798c1](https://github.com/genagent/codex_wrapper_ex/commit/bb798c1d88e9789ed0f1713cfb526e30bf88604a))
* **package:** hex.pm publish prep closes [#17](https://github.com/genagent/codex_wrapper_ex/issues/17) ([#24](https://github.com/genagent/codex_wrapper_ex/issues/24)) ([80ff06e](https://github.com/genagent/codex_wrapper_ex/commit/80ff06e9fe9c503318e9cd947624700f0e30eb06))
* **review:** add Review command with builder and convenience API ([f20e883](https://github.com/genagent/codex_wrapper_ex/commit/f20e88362bbc055f5326e05af0ec2d2157f0b8b1))
* **review:** add Review command with builder and convenience API closes [#4](https://github.com/genagent/codex_wrapper_ex/issues/4) ([18a25d3](https://github.com/genagent/codex_wrapper_ex/commit/18a25d324250ab4ad515bf27c1b291fd5ddd74ea))
* Session and SessionServer for multi-turn ([17e254a](https://github.com/genagent/codex_wrapper_ex/commit/17e254aea4962e236b1e5433d62fb18bdd51f43f))
* **session:** add Session and SessionServer for multi-turn sessions ([99ec08a](https://github.com/genagent/codex_wrapper_ex/commit/99ec08a00d493d01c0166980f1410f93cfa23007)), closes [#5](https://github.com/genagent/codex_wrapper_ex/issues/5)


### Bug Fixes

* close stdin on streaming Port paths ([#38](https://github.com/genagent/codex_wrapper_ex/issues/38)) ([add5f29](https://github.com/genagent/codex_wrapper_ex/commit/add5f2995e873d9da00dc2b72d9771fd558c24e7)), closes [#37](https://github.com/genagent/codex_wrapper_ex/issues/37)
* extract thread_id from Codex events for Session.send multi-turn ([#41](https://github.com/genagent/codex_wrapper_ex/issues/41)) ([d43466d](https://github.com/genagent/codex_wrapper_ex/commit/d43466da1ce81c3c650f9f873aaea7b2e9b42e58)), closes [#40](https://github.com/genagent/codex_wrapper_ex/issues/40)
* update source URL to genagent org ([#42](https://github.com/genagent/codex_wrapper_ex/issues/42)) ([b6526b3](https://github.com/genagent/codex_wrapper_ex/commit/b6526b346ea24b25538dfacaadaad77aa357687c))
* use Port with closed stdin to prevent Codex CLI hang ([#34](https://github.com/genagent/codex_wrapper_ex/issues/34)) ([328ea18](https://github.com/genagent/codex_wrapper_ex/commit/328ea18d495407fb011756b46c5a35dc3e0ebba4)), closes [#33](https://github.com/genagent/codex_wrapper_ex/issues/33)
* **version:** mock binary in version test for CI compatibility closes [#27](https://github.com/genagent/codex_wrapper_ex/issues/27) ([#31](https://github.com/genagent/codex_wrapper_ex/issues/31)) ([41c6572](https://github.com/genagent/codex_wrapper_ex/commit/41c65721ca8510917c389bbc68bb4df58a766e24))

## [0.2.3](https://github.com/genagent/codex_wrapper_ex/compare/v0.2.2...v0.2.3) (2026-04-11)


### Bug Fixes

* update source URL to genagent org ([#42](https://github.com/genagent/codex_wrapper_ex/issues/42)) ([b6526b3](https://github.com/genagent/codex_wrapper_ex/commit/b6526b346ea24b25538dfacaadaad77aa357687c))

## [0.2.2](https://github.com/joshrotenberg/codex_wrapper_ex/compare/v0.2.1...v0.2.2) (2026-04-10)


### Bug Fixes

* close stdin on streaming Port paths ([#38](https://github.com/joshrotenberg/codex_wrapper_ex/issues/38)) ([add5f29](https://github.com/joshrotenberg/codex_wrapper_ex/commit/add5f2995e873d9da00dc2b72d9771fd558c24e7)), closes [#37](https://github.com/joshrotenberg/codex_wrapper_ex/issues/37)
* extract thread_id from Codex events for Session.send multi-turn ([#41](https://github.com/joshrotenberg/codex_wrapper_ex/issues/41)) ([d43466d](https://github.com/joshrotenberg/codex_wrapper_ex/commit/d43466da1ce81c3c650f9f873aaea7b2e9b42e58)), closes [#40](https://github.com/joshrotenberg/codex_wrapper_ex/issues/40)

## [0.2.1](https://github.com/joshrotenberg/codex_wrapper_ex/compare/v0.2.0...v0.2.1) (2026-03-31)


### Bug Fixes

* use Port with closed stdin to prevent Codex CLI hang ([#34](https://github.com/joshrotenberg/codex_wrapper_ex/issues/34)) ([328ea18](https://github.com/joshrotenberg/codex_wrapper_ex/commit/328ea18d495407fb011756b46c5a35dc3e0ebba4)), closes [#33](https://github.com/joshrotenberg/codex_wrapper_ex/issues/33)

## [0.2.0](https://github.com/joshrotenberg/codex_wrapper_ex/compare/v0.1.0...v0.2.0) (2026-03-31)


### Features

* add Config, Command behaviour, and binary discovery ([bbda01e](https://github.com/joshrotenberg/codex_wrapper_ex/commit/bbda01ed8abac909219d1bfcdf800d84abf47697))
* add Config, Command behaviour, and binary discovery closes [#1](https://github.com/joshrotenberg/codex_wrapper_ex/issues/1) ([9b56452](https://github.com/joshrotenberg/codex_wrapper_ex/commit/9b564521b59c7a233846d3739df7d28cf7e47bc6))
* add Exec command, Result struct, and convenience API ([4468180](https://github.com/joshrotenberg/codex_wrapper_ex/commit/4468180d86ca3ff08c4e4b830da38370d435bede))
* add Exec command, Result struct, and convenience API closes [#2](https://github.com/joshrotenberg/codex_wrapper_ex/issues/2) ([4a9bc5b](https://github.com/joshrotenberg/codex_wrapper_ex/commit/4a9bc5b4794c96ae86cf9adedbad7c3f83c6a391))
* add JsonLineEvent, execute_json/2, and stream/2 ([f42eff8](https://github.com/joshrotenberg/codex_wrapper_ex/commit/f42eff88f084158c0780156cd5eb56db447224d0))
* add JsonLineEvent, execute_json/2, and stream/2 closes [#3](https://github.com/joshrotenberg/codex_wrapper_ex/issues/3) ([f92cd07](https://github.com/joshrotenberg/codex_wrapper_ex/commit/f92cd07a663463fb4db378b29c280d4db34af78b))
* Auth, Version, MCP, and Features commands ([4ed2259](https://github.com/joshrotenberg/codex_wrapper_ex/commit/4ed2259f7de0add99584777acf3a248bd41e5609))
* **commands:** add Sandbox, Fork, and Apply commands closes [#13](https://github.com/joshrotenberg/codex_wrapper_ex/issues/13) ([#21](https://github.com/joshrotenberg/codex_wrapper_ex/issues/21)) ([c6b9948](https://github.com/joshrotenberg/codex_wrapper_ex/commit/c6b99484a674af771484cb71d5fa3c14bb386320))
* **completion:** add shell completion script generation closes [#18](https://github.com/joshrotenberg/codex_wrapper_ex/issues/18) ([#20](https://github.com/joshrotenberg/codex_wrapper_ex/issues/20)) ([2029753](https://github.com/joshrotenberg/codex_wrapper_ex/commit/2029753e2eefb950c0bcb741995fbe2b4c2630db))
* **mcp_server:** add McpServer command for codex mcp-server closes [#14](https://github.com/joshrotenberg/codex_wrapper_ex/issues/14) ([#22](https://github.com/joshrotenberg/codex_wrapper_ex/issues/22)) ([bb798c1](https://github.com/joshrotenberg/codex_wrapper_ex/commit/bb798c1d88e9789ed0f1713cfb526e30bf88604a))
* **package:** hex.pm publish prep closes [#17](https://github.com/joshrotenberg/codex_wrapper_ex/issues/17) ([#24](https://github.com/joshrotenberg/codex_wrapper_ex/issues/24)) ([80ff06e](https://github.com/joshrotenberg/codex_wrapper_ex/commit/80ff06e9fe9c503318e9cd947624700f0e30eb06))
* **review:** add Review command with builder and convenience API ([f20e883](https://github.com/joshrotenberg/codex_wrapper_ex/commit/f20e88362bbc055f5326e05af0ec2d2157f0b8b1))
* **review:** add Review command with builder and convenience API closes [#4](https://github.com/joshrotenberg/codex_wrapper_ex/issues/4) ([18a25d3](https://github.com/joshrotenberg/codex_wrapper_ex/commit/18a25d324250ab4ad515bf27c1b291fd5ddd74ea))
* Session and SessionServer for multi-turn ([17e254a](https://github.com/joshrotenberg/codex_wrapper_ex/commit/17e254aea4962e236b1e5433d62fb18bdd51f43f))
* **session:** add Session and SessionServer for multi-turn sessions ([99ec08a](https://github.com/joshrotenberg/codex_wrapper_ex/commit/99ec08a00d493d01c0166980f1410f93cfa23007)), closes [#5](https://github.com/joshrotenberg/codex_wrapper_ex/issues/5)


### Bug Fixes

* **version:** mock binary in version test for CI compatibility closes [#27](https://github.com/joshrotenberg/codex_wrapper_ex/issues/27) ([#31](https://github.com/joshrotenberg/codex_wrapper_ex/issues/31)) ([41c6572](https://github.com/joshrotenberg/codex_wrapper_ex/commit/41c65721ca8510917c389bbc68bb4df58a766e24))
