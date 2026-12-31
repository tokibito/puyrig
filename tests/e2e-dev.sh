#!/bin/bash
# Sets up a virtual machine of Ubuntu 24.04 with examples/dev, as `puyvisor up` does it for a team, and looks
# whether nothing changes the second time and after a restart. Needs KVM and the internet, and takes a few
# minutes.
# $PUYVISOR is the program of https://github.com/tokibito/puyvisor, from PATH by default.
# $PUYRIG_E2E_PROGRAM is a program to test, made by build.sh, instead of a new build.
# The variables are for the shell of the guest
# shellcheck disable=SC2016
set -euo pipefail
cd "$(dirname "$0")/.."
puyvisor=${PUYVISOR:-puyvisor}
program=${PUYRIG_E2E_PROGRAM:-}
if [ -z "$program" ]; then
  program=dist/puyrig-e2e
  ./build.sh "" "$program"
fi
work=$(mktemp -d)
export PUYVISOR_HOME=$work/home
trap 'cd "$work" && "$puyvisor" destroy --force > /dev/null 2>&1; rm -rf "$work"' EXIT
repository=$PWD
cp "$program" "$work/puyrig"
cp -r examples/dev "$work/dev"
cd "$work"
cat > puyvisor.toml <<'EOF'
[vms.puyrig-dev]
image = "ubuntu-24.04"
cpus = 4
memory = 6144
disk = 30
copy = ["./puyrig:bin/puyrig", "./dev:dev"]
provision = """
set -e
sudo install bin/puyrig /usr/local/bin/puyrig
export MYSQL_ROOT_PASSWORD=only-for-this-test
sudo --preserve-env=MYSQL_ROOT_PASSWORD puyrig apply --local dev --project dev --set login=puyvisor
"""
EOF
guest() { "$puyvisor" ssh puyrig-dev -- "$@"; }
again='sudo puyrig apply --local dev --project dev --set login=puyvisor'
"$puyvisor" up
echo '--- the second time'
guest "$again" | tee second.log
grep -q ' unchanged, 0 changed' second.log
echo '--- what is there'
# In a new session, for the new group
guest 'set -ex
  node --version | grep "^v24"
  docker run --rm hello-world | grep "Hello from Docker"
  mysql -uroot -ponly-for-this-test -e "select 1" > /dev/null
  redis-cli ping | grep PONG
  for v in 3.11 3.12 3.13 3.14; do ~/.local/bin/python$v --version; done
  date +%Z | grep JST
  . /etc/default/locale; echo "$LANG" | grep ja_JP.UTF-8
  cloud-sql-proxy --version; ngrok version; gcloud --version | head -1
  ! sudo grep -r only-for-this-test /var/lib/puyrig'
echo '--- after a restart'
"$puyvisor" stop puyrig-dev
"$puyvisor" start puyrig-dev
guest 'sudo puyrig plan --local dev --project dev --set login=puyvisor --fail-on-change' | tail -3
# The first example of the README, too
mkdir readme
awk '/^```toml$/ { inside = 1; next } /^```$/ && inside { exit } inside' "$repository/README.md" > readme/puyrig.toml
cat >> readme/puyrig.local.toml <<'EOF'
[hosts.web1]
ssh = "puyvisor-puyrig-dev"
EOF
echo '--- the same through SSH, as for any other server'
mkdir bin
printf '#!/bin/sh\nexec %s -F "%s/ssh_config" "$@"\n' "$(command -v ssh)" "$PUYVISOR_HOME" > bin/ssh
chmod +x bin/ssh
cat > dev/puyrig.local.toml <<'EOF'
[hosts.dev]
ssh = "puyvisor-puyrig-dev"
roles = ["dev"]
vars = { login = "puyvisor" }
EOF
export MYSQL_ROOT_PASSWORD=only-for-this-test
export PATH=$work/bin:$PATH
./puyrig apply --project dev | tee ssh.log | tail -3
grep -q '26 steps: 26 unchanged, 0 changed' ssh.log
./puyrig plan --project readme
./puyrig apply --project readme
./puyrig apply --project readme | grep '5 steps: 5 unchanged, 0 changed'
guest 'curl -s -H "Host: example.com" http://127.0.0.1:8080/' | grep '^hello from example.com$'
echo 'ok'
