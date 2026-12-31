#!/bin/bash
# Uses SSH from macOS, as far as that goes without a Linux to set up: to this Mac itself, which puyrig refuses, and
# then to one that claims to be Linux, up to the start of the program that was sent. Changes ~/.ssh: only for
# computers that are thrown away, such as those of GitHub.
# $PUYRIG_E2E_PROGRAM is a program to test, relative to the repository, instead of a new build.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -n "${CI:-}" ] || { echo 'only for CI, as it changes this computer'; exit 1; }
program=${PUYRIG_E2E_PROGRAM:-}
if [ -z "$program" ]; then
  program=dist/puyrig
  ./build.sh "" "$program"
fi
program=$PWD/$program

work=$(mktemp -d)
mkdir -p ~/.ssh "$work/claims"
chmod 700 ~/.ssh
[ -e ~/.ssh/id_ed25519 ] || ssh-keygen -q -t ed25519 -N '' -f ~/.ssh/id_ed25519
ssh-keygen -q -t ed25519 -N '' -f "$work/host"
cat ~/.ssh/id_ed25519.pub > "$work/authorized"
cat > "$work/claims/uname" <<'EOF'
#!/bin/sh
[ "${1:-}" = -m ] && echo x86_64 || echo Linux
EOF
# Older versions of macOS have only shasum
cat > "$work/claims/sha256sum" <<'EOF'
#!/bin/sh
exec shasum -a 256 "$@"
EOF
chmod +x "$work"/claims/*
server() { # PORT [OPTION...]
  local port=$1
  shift
  /usr/sbin/sshd -D -e -f /dev/null -p "$port" -h "$work/host" -o "AuthorizedKeysFile=$work/authorized" \
    -o StrictModes=no -o UsePAM=no -o "PidFile=none" "$@" 2> "$work/sshd-$port.log" &
}
server 2222
server 2223 -o "SetEnv=PATH=$work/claims:/usr/bin:/bin:/usr/sbin:/sbin"
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
sleep 2
ssh-keyscan -p 2222 127.0.0.1 >> ~/.ssh/known_hosts 2>/dev/null
ssh-keyscan -p 2223 127.0.0.1 >> ~/.ssh/known_hosts 2>/dev/null

cd "$work"
cat > puyrig.toml <<EOF
[hosts.mac]
ssh = "ssh://$USER@127.0.0.1:2222"
[hosts.claims]
ssh = "ssh://$USER@127.0.0.1:2223"
[[step]]
shell = "true"
always = true
EOF
expect() { # CODE TEXT ARGUMENT...
  local code=0 want=$1 text=$2
  shift 2
  "$program" "$@" > log 2>&1 < /dev/null || code=$?
  if [ "$code" != "$want" ] || ! grep -qF -- "$text" log; then
    echo "FAILED: puyrig $* ended with $code; expected $want and: $text"
    cat log sshd-*.log
    exit 1
  fi
}
expect 0 'no problems found' check
expect 1 'puyrig can only set up Debian and Ubuntu, but this is Darwin' plan mac
# The program has arrived whole, or this would be another message
expect 1 'cannot run on the target' plan claims
sent=$(find ~/.cache/puyrig -type f -size +5000k | wc -l | tr -d ' ')
[ "$sent" = 1 ] || { echo "FAILED: $sent programs in ~/.cache/puyrig"; exit 1; }
echo ok
