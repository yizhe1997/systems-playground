#!/usr/bin/env bats
# Test for self-host/infra/health-proxy: runs the real compose file as a throwaway project on its own
# port. Runs locally with `make test-infra` and in CI (.github/workflows/test-health-proxy.yml). Needs
# curl and a native Linux Docker Engine: under Docker Desktop, host networking is the network of its VM,
# not of the machine, so the file is skipped there.
#
# The status server doubles as the service being checked: it answers "/" with a 404 and "not-found",
# so a line that wants 404 is a healthy service and a line that wants 200 is a broken one.

PORT=18995
TOKEN=test-token
export COMPOSE_PROJECT_NAME=health-proxy-test HEALTH_PORT=$PORT HEALTH_TOKEN=$TOKEN HOST=example.invalid

dc() { docker compose -f "$STACK/docker-compose.yml" -f "$BATS_FILE_TMPDIR/override.yml" "$@"; }
code() { curl -s -m 5 -o /dev/null -w '%{http_code}' "$@"; }
status() { code "http://127.0.0.1:$PORT/$TOKEN/$1"; }

setup_file() {
  case "$(docker info -f '{{.OperatingSystem}}')" in
    *"Docker Desktop"*) skip "needs a native Linux Docker Engine, not Docker Desktop" ;;
  esac
  export STACK="$(cd "$(dirname "$BATS_TEST_FILENAME")/../../self-host/infra/health-proxy" && pwd)"
  cat > "$BATS_FILE_TMPDIR/services.txt" <<EOT
# comment

good       http://127.0.0.1:$PORT/  404
good-text  http://127.0.0.1:$PORT/  404  not-found
bad-code   http://127.0.0.1:$PORT/  200
bad-text   http://127.0.0.1:$PORT/  404  something else
refused    http://127.0.0.1:1/      200
EOT
  # No tunnel labels: on the real host cloudflared-sync would publish this container.
  cat > "$BATS_FILE_TMPDIR/override.yml" <<EOT
services:
  checker:
    volumes:
      - $BATS_FILE_TMPDIR/services.txt:/checker/services.txt:ro
  status:
    labels: !reset {}
EOT
  if dc config | grep -q cloudflare; then echo "tunnel labels still set, refusing to start" >&2; return 1; fi

  dc up -d status
  for _ in $(seq 1 30); do [ "$(code "http://127.0.0.1:$PORT/")" = 404 ] && break; sleep 1; done
  dc up -d checker
  for _ in $(seq 1 30); do [ "$(status refused)" = 503 ] && [ "$(status good)" = 200 ] && break; sleep 1; done
}

teardown_file() { [ ! -f "$BATS_FILE_TMPDIR/override.yml" ] || dc down -v; }

@test "healthy services are 200 service-up" {
  [ "$(status good)" = 200 ]
  [ "$(status good-text)" = 200 ]
  [ "$(curl -s "http://127.0.0.1:$PORT/$TOKEN/good")" = service-up ]
}

@test "wrong status, missing text and refused connection are 503 service-down" {
  [ "$(status bad-code)" = 503 ]
  [ "$(status bad-text)" = 503 ]
  [ "$(status refused)" = 503 ]
  [ "$(curl -s "http://127.0.0.1:$PORT/$TOKEN/refused")" = service-down ]
}

@test "HEAD gets the same status as GET, and a query string changes nothing" {
  [ "$(code -I "http://127.0.0.1:$PORT/$TOKEN/good")" = 200 ]
  [ "$(code -I "http://127.0.0.1:$PORT/$TOKEN/refused")" = 503 ]
  [ "$(status 'good?x=refused')" = 200 ]
  [ "$(status 'refused?good')" = 503 ]
}

@test "wrong token, unknown service and path tricks are 404" {
  for p in "" wrong/good "$TOKEN" "$TOKEN/" "$TOKEN/nope" "$TOKEN/.good" "$TOKEN/good/" "$TOKEN/good/x" \
    "$TOKEN/../good" "$TOKEN/..%2f..%2fetc%2fpasswd" "$TOKEN/%2e%2e/etc/passwd" "$TOKEN/good%00" "$TOKEN/GOOD"; do
    got=$(code --path-as-is "http://127.0.0.1:$PORT/$p")
    # nginx itself refuses some of these with a 400
    [ "$got" = 404 ] || [ "$got" = 400 ] || { echo "/$p -> $got"; return 1; }
  done
}

@test "a result older than 3 minutes is down" {
  dc exec -T checker touch -d '2020-01-01 00:00:00' /results/good
  [ "$(status good)" = 503 ]
}

@test "the token is not in the logs" {
  run dc logs status
  [[ "$output" != *"$TOKEN"* ]]
}

@test "the status server cannot write results, reach the host's loopback ports or leave the host" {
  run dc exec -T status sh -c 'echo up > /results/refused'
  [ "$status" -ne 0 ]
  gateway=$(docker network inspect health-proxy-test_default -f '{{(index .IPAM.Config 0).Gateway}}')
  run dc exec -T status curl -s -m 3 "http://$gateway:$PORT/"
  [ "$status" -ne 0 ]
  run dc exec -T status curl -s -m 3 http://1.1.1.1/
  [ "$status" -ne 0 ]
}

@test "without HEALTH_TOKEN compose refuses to start" {
  run env -u HEALTH_TOKEN docker compose -f "$STACK/docker-compose.yml" config -q
  [ "$status" -ne 0 ]
  [[ "$output" == *HEALTH_TOKEN* ]]
}
