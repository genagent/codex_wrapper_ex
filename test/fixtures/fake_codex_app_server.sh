#!/bin/sh
# Minimal `codex app-server` double for the DuplexSession Port adapter tests.
# Answers initialize, thread/start and turn/start (then completes the turn),
# and exits with status 3 on the made-up method "test/exit".
[ "$1" = "app-server" ] || { echo "unexpected args: $*" >&2; exit 2; }
echo "fake app-server starting" >&2

while IFS= read -r line; do
  id=$(printf '%s' "$line" | sed -n 's/^{"id":\([0-9]*\).*/\1/p')

  case "$line" in
    *'"method":"initialize"'*)
      printf '{"id":%s,"result":{"userAgent":"fake/1.0","codexHome":"/tmp","platformFamily":"unix","platformOs":"linux"}}\n' "$id" ;;
    *'"method":"thread/start"'*)
      printf '{"id":%s,"result":{"thread":{"id":"thr_port"}}}\n' "$id" ;;
    *'"method":"turn/start"'*)
      printf '{"id":%s,"result":{"turn":{"id":"turn_1","status":"inProgress","items":[]}}}\n' "$id"
      printf '{"method":"item/completed","params":{"threadId":"thr_port","turnId":"turn_1","item":{"type":"agentMessage","id":"m1","text":"pong"}}}\n'
      printf '{"method":"turn/completed","params":{"threadId":"thr_port","turn":{"id":"turn_1","status":"completed","items":[]}}}\n' ;;
    *'"method":"test/exit"'*)
      echo "fake app-server exiting" >&2
      exit 3 ;;
  esac
done
