#!/bin/bash
# Sets up an Ubuntu in WSL 2 from Windows through SSH, once with the ssh of Microsoft and once with that of Git.
# Runs in Git Bash. $PUYRIG_E2E_PROGRAM is a program to test, relative to the repository, instead of a new build.
# Changes ~/.ssh and installs a distribution: only for computers that are thrown away, such
# as those of GitHub.
# The variables in the single quotes are for WSL
# shellcheck disable=SC2016
set -euo pipefail
cd "$(dirname "$0")/.."
[ -n "${CI:-}" ] || { echo 'only for CI, as it changes this computer'; exit 1; }
program=${PUYRIG_E2E_PROGRAM:-}
if [ -z "$program" ]; then
  program=dist/puyrig.exe
  ./build.sh "" "$program"
fi
program=$PWD/$program
# From here on: paths for WSL are none to translate
export MSYS_NO_PATHCONV=1 WSL_UTF8=1

distribution=Ubuntu-24.04
wsl.exe --install "$distribution" --no-launch --web-download
[ -e ~/.ssh/id_ed25519 ] || { mkdir -p ~/.ssh && ssh-keygen -q -t ed25519 -N '' -f ~/.ssh/id_ed25519; }
{
  echo "key='$(cat ~/.ssh/id_ed25519.pub)'"
  echo 'set -eu
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends openssh-server sudo > /dev/null
    useradd -m -s /bin/bash lock
    echo lock:s3cret | chpasswd
    echo "lock ALL=(ALL) ALL" > /etc/sudoers.d/lock
    chmod 440 /etc/sudoers.d/lock
    install -d -m 700 -o lock /home/lock/.ssh
    echo "$key" > /home/lock/.ssh/authorized_keys
    chown lock /home/lock/.ssh/authorized_keys
    chmod 600 /home/lock/.ssh/authorized_keys
    systemctl disable --now ssh.socket ssh.service 2>/dev/null || true
    mkdir -p /run/sshd'
} | tr -d '\r' | wsl.exe -d "$distribution" -u root -- bash
# Stays for as long as the test
wsl.exe -d "$distribution" -u root -- /usr/sbin/sshd -D -p 2222 &
server=$!
trap 'kill $server 2>/dev/null || true' EXIT
for _ in $(seq 30); do
  ssh-keyscan -p 2222 127.0.0.1 2>/dev/null > known && [ -s known ] && break
  sleep 1
done
cat known >> ~/.ssh/known_hosts
rm known

work=$(mktemp -d)
cp -r examples/hosts/. "$work"
cd "$work"
sed -i '/^\[hosts/,$d' puyrig.toml
cat >> puyrig.toml <<'EOF'
[hosts.lockbox]
ssh = "ssh://lock@127.0.0.1:2222"
roles = ["demo"]
EOF
sed -i '/^hosts = /d' tasks/look.toml
export DEMO_SECRET=pa55-from-env

expect() { # CODE TEXT ARGUMENT...
  local code=0 want=$1 text=$2
  shift 2
  "$program" "$@" > log 2>&1 < /dev/null || code=$?
  if [ "$code" != "$want" ] || ! grep -qF -- "$text" log || grep -q pa55 log; then
    echo "FAILED: puyrig $* ended with $code; expected $want and: $text"
    cat log
    exit 1
  fi
}
git_path=$PATH
for kind in microsoft git; do
  PATH=$git_path
  [ $kind = git ] || PATH=$(cygpath -u "$SYSTEMROOT")/System32/OpenSSH:$git_path
  echo "--- $kind: $(command -v ssh), $(ssh -V 2>&1)"
  wsl.exe -d "$distribution" -u root -- sh -c 'rm -rf /home/lock/.cache /etc/demo.conf /opt/demo /srv/demo /tmp/made /etc/only-on-lockbox'
  expect 0 'no problems found' check
  # The first connection also sends the program, about 5 MB
  time expect 0 '4 steps: 0 unchanged, 4 to change' plan
  time expect 0 '4 steps: 0 unchanged, 4 changed' apply
  expect 0 '4 steps: 4 unchanged, 0 changed' apply
  # What Windows does not know: that a script may be executed
  [ "$(wsl.exe -d "$distribution" -u root -- stat -c %a /opt/demo/run.sh | tr -d '\r')" = 755 ]
  expect 0 'host = lockbox' run look --set version=2
  sed -i 's/s3cret/wrong/' password.sh
  expect 1 'sudo does not accept the password' apply
  sed -i 's/wrong/s3cret/' password.sh
  echo ok
done
