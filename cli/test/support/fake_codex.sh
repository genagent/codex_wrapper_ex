#!/bin/sh
# Fake `codex` for codexw tests. Logs argv, answers --version and exec --json.
[ -n "$FAKE_CODEX_LOG" ] && printf '%s\n' "$@" > "$FAKE_CODEX_LOG"
case " $* " in
  *" --version "*) echo "codex-cli 0.174.0"; exit 0 ;;
esac
cat > /dev/null
if [ "$FAKE_CODEX_FAIL" = "1" ]; then
  echo '{"type":"thread.started","thread_id":"thr-1"}'
  echo '{"type":"turn.failed","error":{"message":"model refused"}}'
  exit 1
fi
echo '{"type":"thread.started","thread_id":"thr-1"}'
echo '{"type":"turn.started"}'
echo '{"type":"item.completed","item":{"id":"i0","type":"command_execution","command":"ls","exit_code":0,"status":"completed"}}'
echo '{"type":"item.completed","item":{"id":"i1","type":"agent_message","text":"All done."}}'
echo '{"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":3}}'
