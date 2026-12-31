#!/bin/bash
# Sets up containers of several systems from another one through SSH: with root, with sudo without and with a
# password, and with sudo-rs. Needs Docker, and the internet for the images.
# $PUYRIG_E2E_PROGRAM is a program to test, made by build.sh, instead of a new build.
# The variables in the single quotes are for the containers
# shellcheck disable=SC2016
set -euo pipefail
cd "$(dirname "$0")/.."

inside() {
  fail() { echo "FAILED: $1"; cat /tmp/log; exit 1; }
  expect() {
    local code=0 want=$1 text=$2
    shift 2
    puyrig "$@" > /tmp/log 2>&1 < /dev/null || code=$?
    [ "$code" = "$want" ] || fail "puyrig $* ended with $code, not $want"
    grep -qF -- "$text" /tmp/log || fail "puyrig $* did not say: $text"
  }
  mkdir -p /tmp/p && cp -r /project/. /tmp/p && cd /tmp/p
  export DEMO_SECRET=pa55-from-env
  ssh-keyscan rootbox freebox lockbox rustbox 2>/dev/null > ~/.ssh/known_hosts

  expect 0 'no problems found' check
  [ "$(puyrig hosts | wc -l)" = 4 ] || fail 'the hosts'
  expect 0 '4 hosts: 4 done; 4 with changes' plan
  for host in rootbox freebox; do
    ssh "$host" 'test ! -e /etc/demo.conf' || fail 'the plan has changed something'
  done
  expect 2 'the project has 4 hosts' apply
  expect 0 '4 hosts: 4 done; 4 with changes' apply --all
  # What is the same is told once
  grep -q '^--- ' /tmp/log || fail 'no groups'
  grep -q pa55 /tmp/log && fail 'a secret shows'
  grep -q s3cret /tmp/log && fail 'the password shows'
  expect 0 '4 hosts: 4 done; 0 with changes' apply --all
  expect 0 '4 hosts: 4 done; 0 with changes' plan --fail-on-change
  for host in rootbox freebox lockbox rustbox; do
    ssh "$host" 'cat /etc/demo.conf' > /tmp/log
    grep -q "^host = $host\$" /tmp/log || fail "demo.conf of $host"
    ssh "$host" 'stat -c "%a %U" /opt/demo/run.sh /opt/demo/deep/a.txt /tmp/made' | grep -v 'a word' | xargs > /tmp/log
    [ "$(cat /tmp/log)" = '755 root 644 root 644 root' ] || fail "the modes on $host"
  done
  # Nothing of the project or of its secrets stays
  ssh rootbox 'ls /var/lib/puyrig/work; grep -r pa55 /var/lib/puyrig /root/.cache' > /tmp/log 2>&1 || true
  [ ! -s /tmp/log ] || fail 'something is left on the target'
  [ -z "$(find /tmp -maxdepth 1 -name 'puyrig-*')" ] || fail 'something is left here'

  # One host shows everything
  expect 0 'ok        file /etc/demo.conf' apply lockbox
  expect 0 '2 hosts: 2 done' plan tag:sudo --parallel 1
  expect 2 'there is no host `nobox`' plan nobox

  # Tasks: what they say, one after the other, and no further after a failure
  expect 0 '2 hosts: 2 done' run look
  for text in 'host = freebox' 'local: changed'; do
    grep -q "$text" /tmp/log || fail 'the output of the task'
  done
  grep -q pa55 /tmp/log && fail 'a secret shows in a task'
  [ "$(ssh rootbox 'cat /srv/demo/version')" = 1 ] || fail 'what was made here'
  expect 0 'to change shell' run look rootbox --plan --set version=2
  [ "$(ssh rootbox 'cat /srv/demo/version')" = 1 ] || fail 'the plan of a task has changed something'
  expect 0 '3 steps: 0 unchanged, 3 changed' run look rootbox --set version=2
  [ "$(ssh rootbox 'cat /srv/demo/version')" = 2 ] || fail 'the version'
  expect 2 'is not one of the hosts in tasks/look.toml' run look lockbox
  expect 2 'there are: look' run nothing
  ssh rootbox 'mv /etc/demo.conf /etc/demo.old'
  expect 1 '1 failed, 1 not tried' run look
  ssh rootbox 'mv /etc/demo.old /etc/demo.conf'

  # Something fails on one of them: the others go on
  ssh rootbox 'rm /etc/demo.conf; mkdir /etc/demo.conf'
  expect 1 '4 hosts: 3 done, 1 failed' apply --all
  grep -q 'is a directory, not a file' /tmp/log || fail 'the reason'
  expect 1 '1 failed, 3 not tried' apply --all --first 1
  expect 1 'not tried' apply --all --parallel 1 --max-failures 1
  ssh rootbox 'rmdir /etc/demo.conf'
  expect 0 '4 done; 1 with changes' apply --all --first 1

  # Hosts that cannot be reached
  printf '\n[hosts.nowhere]\nssh = "192.0.2.1"\n[hosts.strange]\nssh = "stranger@freebox"\n' >> puyrig.toml
  printf 'Host 192.0.2.1\n ConnectTimeout 1\n' >> ~/.ssh/config
  expect 3 'cannot connect' apply freebox strange
  grep -q 'ssh-add' /tmp/log || fail 'the advice'
  expect 3 '1 not reached' plan freebox nowhere
  mv ~/.ssh/known_hosts /tmp/known
  expect 3 'to look at the key of the host and accept it' plan freebox
  mv /tmp/known ~/.ssh/known_hosts

  # A wrong password goes to one host only
  before=$(ssh lockbox 'cat /tmp/tries' | wc -l)
  sed -i 's/s3cret/wrong/' password.sh
  expect 1 'sudo does not accept the password' apply tag:sudo
  grep -q 'not tried: ' /tmp/log || fail 'the other host'
  sed -i 's/wrong/s3cret/' password.sh
  # Asked for once at the terminal, and not shown
  sed -i '/^\[sudo\]/,/^password/d' puyrig.toml
  expect 1 'the standard input is not a terminal' apply tag:sudo
  (sleep 3; printf 's3cret\r'; sleep 12) | script -qec 'puyrig apply tag:sudo' /dev/null > /tmp/log 2>&1 || fail 'asking'
  grep -q '2 hosts: 2 done' /tmp/log || fail 'the password from the terminal'
  [ "$(grep -o 'Password for sudo' /tmp/log | wc -l)" = 1 ] || fail 'asked more than once'
  grep -q s3cret /tmp/log && fail 'the typed password shows'
  : "$before"

  # The connection breaks: the running step comes to its end, and no other after it
  mkdir -p /tmp/q && cd /tmp/q
  cat > puyrig.toml <<'EOF'
[hosts.freebox]
[[step]]
shell = "sleep 4; touch /tmp/first"
creates = "/tmp/first"
[[step]]
shell = "touch /tmp/second"
creates = "/tmp/second"
EOF
  puyrig apply > /tmp/log 2>&1 &
  sleep 2
  pkill -x ssh
  wait $! && fail 'a broken connection is a success'
  grep -q 'the connection ended before the work was done' /tmp/log || fail 'the broken connection'
  sleep 4
  ssh freebox 'test -e /tmp/first && test ! -e /tmp/second && test -z "$(sudo ls /var/lib/puyrig/work)"' || fail 'after the break'
  expect 0 '1 unchanged, 1 changed' apply
}

if [ "${1:-}" = --inside ]; then
  inside
  exit
fi

program=${PUYRIG_E2E_PROGRAM:-}
if [ -z "$program" ]; then
  program=dist/puyrig-e2e
  ./build.sh "" "$program"
fi
work=$(mktemp -d)
network=puyrig-e2e
names=(rootbox freebox lockbox rustbox puyrig-e2e-controller)
clean() {
  docker rm -f "${names[@]}" > /dev/null 2>&1 || true
  docker network rm "$network" > /dev/null 2>&1 || true
}
trap 'clean; rm -r "$work"' EXIT
clean

mkdir "$work/image"
cat > "$work/image/Dockerfile" <<'EOF'
ARG BASE
FROM $BASE
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends openssh-server openssh-client sudo procps util-linux bsdutils > /dev/null
RUN mkdir -p /run/sshd /root/.ssh && chmod 755 /run/sshd && useradd -m -s /bin/bash free && useradd -m -s /bin/bash lock \
  && echo 'lock:s3cret' | chpasswd \
  && echo 'free ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/free && echo 'lock ALL=(ALL) ALL' > /etc/sudoers.d/lock \
  && chmod 440 /etc/sudoers.d/* \
  && echo 'echo a word of the shell' >> /home/free/.profile && sed -i '1i echo a word of bash' /home/free/.bashrc
COPY key.pub /tmp/
RUN for home in /root /home/free /home/lock; do \
    install -d -m 700 $home/.ssh && install -m 600 /tmp/key.pub $home/.ssh/authorized_keys; done \
  && chown -R free /home/free/.ssh && chown -R lock /home/lock/.ssh && touch /tmp/tries
CMD ["/usr/sbin/sshd", "-D", "-e"]
EOF
docker run --rm debian:13 true
docker build -q --network host -t puyrig-e2e-key - <<< $'FROM debian:13\nRUN apt-get update -qq && apt-get install -y -qq --no-install-recommends openssh-client > /dev/null' > /dev/null
docker run --rm puyrig-e2e-key sh -c 'ssh-keygen -q -t ed25519 -N "" -f /k && cat /k' > "$work/key"
chmod 600 "$work/key"
docker run --rm -i puyrig-e2e-key sh -c 'umask 077; cat > /k; ssh-keygen -y -f /k' < "$work/key" > "$work/image/key.pub"
cat > "$work/config" <<'EOF'
Host rootbox
  User root
Host freebox
  User free
Host lockbox rustbox
  User lock
EOF

docker network create "$network" > /dev/null
i=0
for base in debian:12 debian:13 ubuntu:24.04 ubuntu:26.04; do
  tag=puyrig-e2e-ssh-$(tr -c 'a-z0-9\n' - <<< "$base")
  docker build -q --network host --build-arg "BASE=$base" -t "$tag" "$work/image" > /dev/null
  docker run -d --init --name "${names[$i]}" --network "$network" "$tag" > /dev/null
  i=$((i + 1))
done
docker run -d --init --name puyrig-e2e-controller --network "$network" \
  -v "$(realpath "$program"):/usr/local/bin/puyrig:ro" -v "$PWD/examples/hosts:/project:ro" \
  -v "$PWD/tests/e2e-ssh.sh:/e2e.sh:ro" puyrig-e2e-ssh-debian-13 sleep 600 > /dev/null
docker cp -q "$work/key" puyrig-e2e-controller:/root/.ssh/id_ed25519
docker cp -q "$work/config" puyrig-e2e-controller:/root/.ssh/config
docker exec puyrig-e2e-controller chown -R root:root /root/.ssh
docker exec puyrig-e2e-controller chmod 600 /root/.ssh/id_ed25519 /root/.ssh/config
docker exec puyrig-e2e-controller bash /e2e.sh --inside
echo 'ok'
