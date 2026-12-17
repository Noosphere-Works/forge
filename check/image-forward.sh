#!/usr/bin/env bash
# Runs a forwarding image's server (`lib/image-forward.nix`) against a
# stand-in upstream (`upstream.py`) and checks the forward's rules: request
# headers reach the upstream unchanged (`Origin` and `Sec-Fetch-*` among
# them), each `Set-Cookie` stays its own field, a 303 reaches the client with
# its `Location` untouched and is not followed, the upstream's
# `Cache-Control` is not replaced by the site's, and the site's own files,
# fallback page and `/health` are still served.
#
# Usage: image-forward.sh <caddy> <config> <upstream.py> <port> <upstream port>
set -euo pipefail

caddy=$1
config=$2
upstream=$3
port=$4
upstream_port=$5
work=$(mktemp -d)
pids=()

cleanup() {
  for pid in "${pids[@]}"; do
    kill "$pid" 2> /dev/null || true
  done
}
trap cleanup EXIT

fail() {
  echo "image-forward: $*" >&2
  exit 1
}

python3 "$upstream" "$upstream_port" &
pids+=("$!")
HOME="$work" XDG_DATA_HOME="$work" XDG_CONFIG_HOME="$work" \
  "$caddy" run --config "$config" > "$work/caddy.log" 2>&1 &
pids+=("$!")

for _ in $(seq 50); do
  if curl -sf "http://127.0.0.1:$port/health" > /dev/null &&
    curl -s "http://127.0.0.1:$upstream_port/" > /dev/null; then
    break
  fi
  sleep 0.2
done
curl -sf "http://127.0.0.1:$port/health" > /dev/null || {
  cat "$work/caddy.log" >&2
  fail "the server did not answer /health"
}

# A sign-in call as a browser makes it, answered with a redirect.
curl -s -o "$work/body" -D "$work/head" -X POST \
  "http://127.0.0.1:$port/v1/redirect/github?next=%2Fc%2F1" \
  -H 'Origin: https://noet.fly.dev' \
  -H 'Sec-Fetch-Site: same-origin' \
  -H 'Sec-Fetch-Mode: cors' \
  -H 'Sec-Fetch-Dest: empty' \
  -H 'Cookie: __Host-magos_session=s0; magos_state=t0' \
  -H 'Authorization: Bearer brw_token' \
  -H 'User-Agent: Mozilla/5.0 (forward check)' \
  -H 'client-api: 2' \
  -H 'Cache-Control: no-cache' \
  -H 'X-Forwarded-Proto: https' \
  -H 'Content-Type: application/json' \
  --data '{"provider":"github"}'

tr -d '\r' < "$work/head" > "$work/fields"
head -n 1 "$work/fields" | grep -q '^HTTP/1.1 303' ||
  fail "the redirect was not passed as a 303: $(head -n 1 "$work/fields")"

received() {
  jq -r --arg name "$1" '[.headers[] | select(.[0] == $name) | .[1]] | join("\n")' "$work/body"
}
expect_received() {
  local value
  value=$(received "$1")
  [ "$value" = "$2" ] || fail "the upstream received $1 \"$value\", not \"$2\""
}

expect_received origin 'https://noet.fly.dev'
expect_received sec-fetch-site 'same-origin'
expect_received sec-fetch-mode 'cors'
expect_received sec-fetch-dest 'empty'
expect_received cookie '__Host-magos_session=s0; magos_state=t0'
expect_received authorization 'Bearer brw_token'
expect_received user-agent 'Mozilla/5.0 (forward check)'
expect_received client-api '2'
expect_received cache-control 'no-cache'
expect_received x-forwarded-proto 'https'
expect_received accept-encoding ''
[ "$(jq -r .method "$work/body")" = POST ] || fail "the method changed"
[ "$(jq -r .path "$work/body")" = '/v1/redirect/github?next=%2Fc%2F1' ] ||
  fail "the path reached the upstream as $(jq -r .path "$work/body")"
[ "$(jq -r .body "$work/body")" = '{"provider":"github"}' ] || fail "the body changed"

# The answer's fields, as the client got them.
field() {
  grep -i "^$1:" "$work/fields" | sed 's/^[^:]*: //'
}
expect_field() {
  local value
  value=$(field "$1")
  [ "$value" = "$2" ] || fail "the client got $1 \"$value\", not \"$2\""
}

expect_field location 'https://github.com/login/oauth/authorize?state=a%2Fb'
expect_field set-cookie "$(printf '%s\n%s' \
  '__Host-magos_session=s1; Path=/; Secure; HttpOnly; SameSite=Lax' \
  'magos_state=s2; Path=/v1/; Secure; HttpOnly')"
expect_field cache-control 'no-store'
expect_field retry-after '7'
expect_field magos-api '3'

# The site itself.
curl -s -o "$work/page" -D "$work/page-head" "http://127.0.0.1:$port/c/1"
grep -q 'forward check page' "$work/page" || fail "the fallback page was not served for /c/1"
tr -d '\r' < "$work/page-head" | grep -qi '^cache-control: no-cache$' ||
  fail "the page was not sent with Cache-Control: no-cache"
curl -s -D "$work/asset-head" -o /dev/null "http://127.0.0.1:$port/assets/app.js"
tr -d '\r' < "$work/asset-head" | grep -qi '^cache-control: public, max-age=31536000, immutable$' ||
  fail "/assets/app.js was not sent immutable"

echo "image-forward: the forward passed every check"
