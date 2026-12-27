#!/bin/sh
# Checks every service in services.txt once a minute and writes "up" or "down" to /results/<name>.
# The status server treats a result older than 3 minutes as down, so a dead checker cannot leave a
# stale "up" behind.

check() {
  name=$1 url=$2 want=$3 text=$4
  result=down
  # The status code is appended on its own last line.
  if out=$(curl -s -m 10 -w '\n%{http_code}' "$url") && [ "${out##*
}" = "$want" ]; then
    case $out in *"$text"*) result=up ;; esac
  fi
  # Write then rename, so the status server never reads a half-written file.
  echo "$result" > "/results/.$name" && mv "/results/.$name" "/results/$name"
}

while :; do
  # In parallel, so several hanging services cannot delay the others past the 3 minutes.
  while read -r name url want text; do
    case $name in ''|'#'*) continue ;; esac
    check "$name" "$url" "$want" "$text" &
  done < /checker/services.txt
  wait
  sleep 60
done
