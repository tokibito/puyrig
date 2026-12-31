#!/bin/bash
# Sets up a new container of each IMAGE with examples/files, at the same time, and looks whether a
# second run changes nothing. Needs Docker.
# $PUYRIG_E2E_PROGRAM is a program to test instead of a new build.
# Usage: tests/e2e.sh [IMAGE...]
# Messages with backquotes, and a file of the containers
# shellcheck disable=SC2016,SC1091
set -euo pipefail
cd "$(dirname "$0")/.."

inside() {
  cd /project
  fail() { echo "FAILED: $1"; cat /tmp/log; exit 1; }
  # expect CODE TEXT ARGUMENT...
  expect() {
    local code=0 want=$1 text=$2
    shift 2
    puyrig "$@" > /tmp/log 2>&1 || code=$?
    [ "$code" = "$want" ] || fail "puyrig $* ended with $code, not $want"
    grep -qF -- "$text" /tmp/log || fail "puyrig $* did not say: $text"
  }
  echo keep >> /etc/services
  mkdir -p /etc/app && touch /etc/app/old.conf
  expect 0 'no problems found' check
  expect 4 'to change' plan --local app --fail-on-change
  [ ! -e /opt/app ] || fail 'the plan has changed something'
  expect 0 ' changed' apply --local app
  expect 0 ' unchanged, 0 changed' apply --local app
  expect 0 ' unchanged, 0 to change' plan --local app --fail-on-change

  [ "$(hello-world)" = 'hello, world' ] || fail 'hello-world'
  [ "$(stat -c '%a %U' /etc/app/app.conf /tmp/app-nobody | xargs)" = '640 root 644 nobody' ] || fail 'the owners'
  grep -q "^system = $(. /etc/os-release && echo "$ID $VERSION_ID")\$" /etc/app/app.conf || fail 'the facts'
  [ "$(grep -cxE 'keep|app 8080/tcp' /etc/services)" = 2 ] || fail 'the block'
  [ "$(ls /etc/app)" = $'app.conf\napp.conf.sha256\nconf.d' ] || fail 'the contents of /etc/app'

  # A change by hand is found and set right
  echo wrong >> /etc/app/app.conf
  expect 0 '1 changed' apply --local app
  expect 0 '0 to change' plan --local app --fail-on-change
  # Another port changes the file, the block and the checksum
  expect 0 '3 changed' apply --local app --set port=9090
  # Cut short in the middle: the next run does the rest
  rm -r /etc/app /opt/app
  mv /etc/services /tmp/services
  expect 1 'there is no file `/etc/services`' apply --local app
  mv /tmp/services /etc/services
  expect 0 ' changed' apply --local app
  expect 0 ' unchanged, 0 changed' apply --local app
  # A mistake anywhere stops it before the first change
  cp -r /project /tmp/wrong
  printf '\n[[step]]\nfile = "/etc/x"\ncontnet = ""\n' >> /tmp/wrong/roles/app.toml
  rm -r /opt/app
  expect 2 'did you mean `content`?' apply --local app --project /tmp/wrong
  [ ! -e /opt/app ] || fail 'changed something in spite of a mistake'
}

if [ "${1:-}" = --inside ]; then
  inside
  exit
fi

program=${PUYRIG_E2E_PROGRAM:-}
if [ -z "$program" ]; then
  program=dist/puyrig-e2e
  puy build puyrig -o "$program"
fi
images=("$@")
[ $# -gt 0 ] || images=(debian:12 debian:13 ubuntu:24.04)
logs=$(mktemp -d)
trap 'rm -r "$logs"' EXIT
pids=()
for i in "${!images[@]}"; do
  docker run --rm --init --network none \
    -v "$(realpath "$program"):/usr/local/bin/puyrig:ro" \
    -v "$PWD/examples/files:/project:ro" -v "$PWD/tests/e2e.sh:/e2e.sh:ro" \
    "${images[$i]}" bash /e2e.sh --inside > "$logs/$i" 2>&1 &
  pids+=($!)
done
result=0
for i in "${!images[@]}"; do
  if wait "${pids[$i]}"; then
    echo "ok      ${images[$i]}"
  else
    result=1
    echo "FAILED  ${images[$i]}"
    cat "$logs/$i"
  fi
done
exit $result
