#!/bin/bash
# Sets up new containers in which systemd runs with examples/app, and looks whether a second run changes
# nothing. Then what else there is for packages and services. Needs Docker and the internet.
# $PUYRIG_E2E_PROGRAM is a program to test instead of a new build.
# $PUYRIG_E2E_CA is a directory with .crt files to trust, for a network with an authority of its own.
# Usage: tests/e2e-system.sh [IMAGE...]
# Messages with backquotes, and a file of the containers
# shellcheck disable=SC2016,SC1091
set -euo pipefail
cd "$(dirname "$0")/.."

inside() {
  fail() { echo "FAILED: $1"; cat /tmp/log; exit 1; }
  # expect CODE TEXT ARGUMENT...
  expect() {
    local code=0 want=$1 text=$2
    shift 2
    puyrig "$@" > /tmp/log 2>&1 || code=$?
    [ "$code" = "$want" ] || fail "puyrig $* ended with $code, not $want"
    grep -qF -- "$text" /tmp/log || fail "puyrig $* did not say: $text"
  }
  # settle: the project in /tmp/p, read from the standard input, twice
  settle() {
    mkdir -p /tmp/p && cat > /tmp/p/puyrig.toml
    expect 0 ' changed' apply --local --project /tmp/p
    grep -q ' 0 changed' /tmp/log && fail 'nothing was changed at first'
    expect 0 ' 0 changed' apply --local --project /tmp/p
  }
  . /etc/os-release
  update-ca-certificates > /dev/null 2>&1

  cp -r /project /tmp/app
  cd /tmp/app
  expect 0 'no problems found' check
  expect 0 'not known yet' plan --local
  id app > /dev/null 2>&1 && fail 'the plan has changed something'
  expect 0 ' 0 unchanged' apply --local
  expect 0 ' unchanged, 0 changed' apply --local
  expect 0 ' unchanged, 0 to change' plan --local --fail-on-change
  get() { busybox wget -qO- "http://127.0.0.1:$1/"; }
  [ "$(get 8080)" = 'hello from puyrig' ] || fail 'the web server'
  id -nG alice | grep -q app-admins || fail 'the group'
  [ "$(stat -c '%a %U' /home/alice/.ssh /home/alice/.ssh/authorized_keys | xargs)" = '700 alice 600 alice' ] || fail 'the keys'
  [ "$(systemctl show cron -p Nice --value)" = 5 ] || fail 'the override'
  [ "$(date +%Z)" = JST ] || fail 'the time zone'
  systemctl is-enabled --quiet app app-report.timer || fail 'not enabled'

  # A task that brings a new version, and restarts the service for it
  before=$(systemctl show app -p MainPID --value)
  expect 0 'local: changed' run deploy --local --set version=2
  [ "$(get 8080)" = 'hello from version 2' ] || fail 'the new version'
  [ "$(systemctl show app -p MainPID --value)" != "$before" ] || fail 'no restart'
  cp files/www/index.html /srv/app/www/
  expect 0 ' unchanged, 0 changed' apply --local

  # A new file for the service restarts it, also when that was missed
  expect 0 'restart it, as /etc/app.env changed' apply --local --set port=8081
  [ "$(get 8081)" = 'hello from puyrig' ] || fail 'the new port'
  echo 'PORT=8080' > /etc/app.env
  expect 0 'restart it, as /etc/app.env changed' apply --local
  get 8080 > /dev/null || fail 'the old port'
  # So does a new unit, with a daemon-reload
  sed -i 's/small/tiny/' files/app.service
  expect 0 'restart it' apply --local
  [ "$(systemctl show app -p Description --value)" = 'A tiny web server' ] || fail 'the new unit'
  # A unit with a mistake does not get into place
  sed -i 's/^ExecStart=.*/ExecStart=\/no\/such/' files/app.service
  expect 1 'is not executable' apply --local
  grep -q busybox /etc/systemd/system/app.service || fail 'the wrong unit is there'
  # One that ends at once is a failure, though systemd starts it
  sed -i 's/^ExecStart=.*/ExecStart=\/bin\/sh -c "echo oh no; sleep 0.5; exit 3"/' files/app.service
  expect 1 'oh no' apply --local
  expect 1 'does not keep running' apply --local
  cp /project/files/app.service files/
  expect 0 ' changed' apply --local
  expect 0 ' unchanged, 0 changed' apply --local

  settle <<'EOF'
[[step]]
service = "app-report.timer"
state = "absent"
[[step]]
service = "app"
state = "absent"
[[step]]
service = "cron"
enabled = false
running = false
[[step]]
user = "bob"
state = "absent"
EOF
  pgrep -x busybox > /dev/null && fail 'the service still runs'
  [ -e /home/bob ] || fail 'the home directory is gone'

  # Packages: virtual ones, removal, a file, and answers
  mkdir -p /tmp/deb/DEBIAN /tmp/p
  for version in 1.0 2.0; do
    printf 'Package: puydemo\nVersion: %s\nArchitecture: all\nMaintainer: x <x@example.com>\nDepends: tree\nDescription: demo\n' $version \
      > /tmp/deb/DEBIAN/control
    chmod 755 /tmp/deb /tmp/deb/DEBIAN
    dpkg-deb -b /tmp/deb /tmp/p/$version.deb > /dev/null
  done
  settle <<'EOF'
[secrets]
answer = { file = "answer" }
[[step]]
apt = ["libz-dev", "debconf"]
[[step]]
deb = "puydemo"
source = "1.0.deb"
[[step]]
apt = ["cron"]
state = "absent"
EOF
  dpkg -s tree > /dev/null 2>&1 || fail 'a package that the file depends on'
  printf '[[step]]\ndeb = "puydemo"\nsource = "2.0.deb"\n' | settle
  # An older one does not take its place
  printf '[[step]]\ndeb = "puydemo"\nsource = "1.0.deb"\n' > /tmp/p/puyrig.toml
  expect 0 ' 0 changed' apply --local --project /tmp/p
  echo 's3cr3t.example.com' > /tmp/p/answer
  settle <<'EOF'
[secrets]
answer = { file = "answer" }
[[step]]
apt = ["postfix"]
recommends = false
debconf = [
  { question = "postfix/main_mailer_type", type = "select", value = "Local only" },
  { question = "postfix/mailname", type = "string", value = { secret = "answer" } },
]
[[step]]
apt = ["locales"]
[[step]]
locale = "ja_JP.UTF-8"
EOF
  [ "$(cat /etc/mailname)" = s3cr3t.example.com ] || fail 'the answer'
  grep -q s3cr3t /tmp/log && fail 'a secret shows'
  LC_ALL=ja_JP.UTF-8 locale charmap | grep -q UTF-8 || fail 'the locale'

  # A repository that does not work leaves apt as it was
  printf -- '-----BEGIN PGP PUBLIC KEY BLOCK-----\n' > /tmp/p/key.asc
  printf '[[step]]\napt_repository = "wrong"\nuris = ["http://127.0.0.1:9"]\nsuites = ["x"]\ncomponents = ["main"]\nkey = "key.asc"\n' \
    > /tmp/p/puyrig.toml
  expect 1 'apt-get update' apply --local --project /tmp/p
  if ls /etc/apt/*/wrong.* > /dev/null 2>&1; then fail 'the repository is there'; fi
  apt-get update -qq || fail 'apt is broken'
  printf '[[step]]\nppa = "deadsnakes/ppa"\n[[step]]\napt = ["python3.13-venv"]\n' > /tmp/p/puyrig.toml
  if [ "$ID" = ubuntu ]; then
    settle < <(cat /tmp/p/puyrig.toml)
    python3.13 --version > /dev/null || fail 'the PPA'
    printf '[[step]]\nppa = "deadsnakes/ppa"\nstate = "absent"\n' | settle
    [ ! -e /etc/apt/keyrings/ppa-deadsnakes-ppa.asc ] || fail 'the key is still there'
  else
    expect 2 'only for Ubuntu, but this is debian' apply --local --project /tmp/p
  fi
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
work=$(mktemp -d)
mkdir "$work/ca"
[ -z "${PUYRIG_E2E_CA:-}" ] || cp "$PUYRIG_E2E_CA"/*.crt "$work/ca"
names=()
trap 'docker rm -f "${names[@]}" > /dev/null 2>&1; rm -r "$work"' EXIT

run() { # IMAGE NAME
  printf 'FROM %s\nRUN apt-get update -qq && apt-get install -y -qq --no-install-recommends systemd dbus ca-certificates tzdata procps\n' "$1" |
    docker build -q --network host -t "$2" - &&
    docker run -d --name "$2" --privileged --cgroupns private --network host --tmpfs /run --tmpfs /tmp \
      -v "$(realpath "$program"):/usr/local/bin/puyrig:ro" -v "$PWD/examples/app:/project:ro" \
      -v "$PWD/tests/e2e-system.sh:/e2e.sh:ro" -v "$work/ca:/usr/local/share/ca-certificates:ro" \
      "$2" /lib/systemd/systemd &&
    sleep 3 &&
    docker exec -e https_proxy -e HTTPS_PROXY "$2" bash /e2e.sh --inside
}
result=0
# One after the other: with the network of the host, as a proxy may be on it, the ports would collide
for image in "${images[@]}"; do
  name=puyrig-e2e-$(tr -c 'a-z0-9\n' - <<< "$image")
  names+=("$name")
  if run "$image" "$name" > "$work/log" 2>&1; then
    echo "ok      $image"
  else
    result=1
    echo "FAILED  $image"
    tail -60 "$work/log"
  fi
  docker rm -f "$name" > /dev/null 2>&1
done
exit $result
