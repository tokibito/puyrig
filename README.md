# puyrig

Brings servers into the state that you describe, one or a hundred at a time, over SSH. It is a single program, and the servers need
nothing installed beforehand, not even Python.

> [!WARNING]
> **New.** It is tested on fresh computers, but has not been used on servers for long. Look at `puyrig plan` first.

- You write how things should be, and puyrig finds out what is missing and changes only that. The second run changes nothing.
- `plan` shows the changes, with the difference of files, before anything happens.
- Mistakes in the description are found before the first change, with the file and the line.
- What would change something at every run is an error: a command without a condition, or two steps that undo each other.

You can use it on Linux, macOS and Windows. The servers are Debian or Ubuntu, on x86_64 or arm64: tried with Debian 12 and 13 and Ubuntu
24.04, and through SSH also with Ubuntu 26.04.

## Installation

One line installs the latest [release](https://github.com/tokibito/puyrig/releases) on your computer. Run it again to update.

**Linux and macOS**:

```
curl -fsSL https://raw.githubusercontent.com/tokibito/puyrig/main/install.sh | sh
```

**Windows**, in PowerShell:

```
irm https://raw.githubusercontent.com/tokibito/puyrig/main/install.ps1 | iex
```

- The scripts ([install.sh](install.sh), [install.ps1](install.ps1)) check the hash of the download, and need neither root nor an
  administrator.
- The program goes to `~/.local/bin`, and on Windows to `%USERPROFILE%\.local\bin`. If that is not in `PATH`, the script asks whether
  to add it.
- `PUYRIG_VERSION` (such as `0.1.0`) and `PUYRIG_INSTALL_DIR` choose another version or folder, and `PUYRIG_SILENT=1` asks nothing, shows
  only errors and adds the folder to `PATH`, unless `PUYRIG_ADD_TO_PATH=0`. On Linux and macOS, set them for `sh`:
  `curl ... | PUYRIG_VERSION=0.1.0 sh`.
- Earlier versions of the script for Windows used `%LOCALAPPDATA%\Programs\puyrig`. If you have that folder, delete it after the update, as
  the old program in it may run instead of the new one.
- There are programs for x86_64 and arm64 on each system. That for Windows on arm64 is built, but nobody has tried it yet.

You need nothing on the servers. Only for a computer that is to set up itself, without SSH, install puyrig there, with `| sudo sh`.

## Getting started

Make a directory with a file `puyrig.toml`, and name a server that you reach with `ssh web1`:

```toml
[vars]
domain = "example.com"

[hosts.web1]                    # or with an address: ssh = "admin@192.0.2.10"

[[step]]
apt = ["nginx"]

[[step]]
file = "/etc/nginx/conf.d/site.conf"
content = """
server {
  listen 8080;
  server_name {{domain}};
  root /srv/site;
}
"""

[[step]]
directory = "/srv/site"

[[step]]
file = "/srv/site/index.html"
content = "hello from {{domain}}\n"

[[step]]
service = "nginx"
enabled = true
running = true
restart_on = ["/etc/nginx/conf.d/site.conf"]
```

```
puyrig check                    # look for mistakes, without a server
puyrig plan                     # what would change
puyrig apply                    # change it
puyrig apply                    # and see that nothing is left to change
```

On the computer itself, use `sudo puyrig plan --local` and `sudo puyrig apply --local`. There are [examples](examples):
[hosts](examples/hosts) through SSH, [files](examples/files) and commands, a [program of one's own](examples/app) as a service, and a
[computer for development](examples/dev) with databases, Docker, Python and Node.js.

To try it without a server, make a virtual machine, for example with [puyvisor](https://github.com/tokibito/puyvisor). To set up all that
its users make, let `puyvisor.toml` do it:

```toml
[vms.dev]
image = "ubuntu-24.04"
copy = ["./setup:setup"]        # the directory with puyrig.toml
provision = """
set -e
curl -fsSL https://raw.githubusercontent.com/tokibito/puyrig/main/install.sh | sudo sh
sudo puyrig apply --local --project setup
"""
```

## Servers through SSH

The names are those of your `~/.ssh/config`, or have an address:

```toml
[hosts.web1]                    # as in `ssh web1`
roles = ["web"]                 # roles/web.toml

[hosts."db[01-12]"]             # db01 to db12
ssh = "admin@{{host}}.example.com"
roles = ["db"]
tags = ["db"]
```

```
puyrig plan                     # all of them
puyrig apply web1 tag:db        # some of them
puyrig apply --all --first 1    # one, and then the others if it is all right
```

- puyrig uses the program `ssh`, with your configuration, keys, agent and jump hosts, and one connection for each server. Connect once by
  yourself before, to accept the key of the server.
- It needs `sudo` on the server unless you log in as root, `sh` and the usual programs of Linux, and nothing else. It puts itself into
  `~/.cache/puyrig` there (about 11 MB) and takes away older ones.
- 20 servers at the same time by default; `--parallel` or `parallel = 50` in the project changes that. With 100 at once, puyrig and its
  `ssh` took about 190 MB here.
- What fails on one server does not stop the others. `--max-failures` ends the run after so many. The output of each is kept in
  `~/.local/state/puyrig/logs`.
- When the connection breaks, the server finishes the step it is at, and no more. Run the same command again.
- Works from Linux, and from Windows with the `ssh` of Microsoft or that of Git. From macOS, only the connection and the sending have been
  tried so far.

If `sudo` wants a password, puyrig asks for it once and uses it for all. Or say where it is:

```toml
[secrets]
sudo = { command = ["pass", "servers/{{host}}"] }

[sudo]
password = "sudo"
```

One server gets the password first, and the others only when that has accepted it. `sudo_password` in a host names another secret, and
`sudo = false` does without `sudo`.

## The project

| File | Contents |
| --- | --- |
| `puyrig.toml` | `[vars]`, `[secrets]`, `[sudo]`, `[hosts.NAME]`, and `[[step]]` for all hosts |
| `puyrig.local.toml` | `[vars]`, `[secrets]` and `[hosts.NAME]` that only you have; add it to `.gitignore` |
| `tasks/NAME.toml` | a task for `puyrig run NAME` |
| `roles/NAME.toml` | `[vars]` and `[[step]]` of a role, for the hosts that name it, or `apply --local NAME` |

Steps run in the order in which they are written, those of `puyrig.toml` first. puyrig stops at the first that fails; correct the cause
and run it again. A step that you take out of the project leaves on the computer what it has made: use `state = "absent"` to remove it.

### Steps

| Step | Items |
| --- | --- |
| `file = "/path"` | `content` or `source`; `template`, `owner`, `group`, `mode` |
| `block = "/path"` | a few lines in a file that exists: `name`, `content` or `source`; `template`, `comment` (`#`) |
| `directory = "/path"` | `source` to copy a directory of the project; `owner`, `group`, `mode` |
| `link = "/path"` | `target` |
| `download = "/path"` | `url` and `sha256`, or `unpinned = true`; `extract` for one file of an archive, `unpack = true` for all, with `strip = "1"`; `owner`, `group`, `mode` |
| `apt = ["package"]` | `debconf`, `recommends = false` |
| `deb = "package"` | `source`, or `url` with `sha256` and `version` |
| `apt_repository = "name"` | `uris`, `suites`, `components`, `architectures`; `key`, or `key_url` with `key_sha256` |
| `ppa = "owner/name"` | only on Ubuntu |
| `service = "name"` | `unit`, `override`, `template`, `enabled`, `running`, `masked`, `restart_on`, `reload_on` |
| `user = "name"` | `groups`, `authorized_keys`, `home`, `shell`, `system = true` |
| `group = "name"` | `system = true` |
| `timezone = "Asia/Tokyo"` | |
| `locale = "ja_JP.UTF-8"` | |
| `command = ["program", "argument"]` | one of `creates`, `unless`, `only_if`, or `always = true`; `dir`, `env`, `stdin`, `run_as` |
| `shell = "script"` | the same; it stops at the first line that fails |

- `state = "absent"` works for all but `download`, `deb`, `timezone`, `locale` and commands. A directory has to be empty, unless there is `recursive = true`.
- What you leave out of `owner`, `group` and `mode` stays as it is. New files get `0644`, new directories `0755`.
- `directory` with `source` does not remove what else is in the directory. Files that you may execute get `0755`, others `0644`.
- `creates` is a path, `unless` and `only_if` are for the shell. A command runs only if there is no `creates`, `unless` fails and
  `only_if` succeeds, and afterwards that must no longer be so. `plan` runs `unless` and `only_if`, too, so they must not change
  anything.
- The difference of a file that others may not read is not shown.
- A download gets its name only when its hash is right. A new `sha256` replaces the file; one that is `unpinned` stays as it is.
  puyrig unpacks `.tar` and `.tar.gz`.
- `apt` installs what is missing, also when only another package provides the name. It does not update what is there. A `deb` that is
  installed in a newer version stays, too.
- `debconf` answers questions of a package before it is installed: a list of `{ question, type, value }`, with `package` if it is not the
  first of the list. It has no effect on packages that are there already.
- When a new repository does not work, puyrig takes it away again.
- `service` puts `unit` into `/etc/systemd/system`, and `override` next to a unit that belongs to a package. New ones restart the
  service, and so does each change of the files in `restart_on`, by whom and whenever it was made; `reload_on` only reloads it. For a
  service of which puyrig does not know what it has read, that is once at the beginning.
- A service that ends right after its start is a failure; the end of its journal is shown.
- `groups` and `authorized_keys` add to what a user has, and take nothing away. The home directory of a removed user stays.

puyrig keeps what it cannot see in `/var/lib/puyrig`: which files a service has read, and from which archives files are. Without it, a
service restarts and an archive is unpacked once more. The output of the last `apt-get` is there, too.

### Variables and conditions

- `{{name}}` stands for a variable, in all texts and in files with `template = true`. `{{` with anything but a name stays as it is.
- The target adds `os`, `family` (`debian`), `distro` (`ubuntu`), `distro_version` (`24.04`), `codename` (`noble`), `arch` (`amd64` or
  `arm64`) and `host`, the name in the project.
- The strongest value counts: `--set NAME=VALUE`, then the host, `puyrig.local.toml`, `puyrig.toml`, and last the role. `vars` in a step
  are stronger than all of these.
- `{ amd64 = "x86_64", arm64 = "aarch64" }` as a value takes the one for the target.
- `when = { distro = "ubuntu", distro_version = ["22.04", "24.04"] }` leaves the step out where this is not so.
- `each = ["a", "b"]` repeats a step with `{{item}}`; with tables such as `{ name = "a" }`, use `{{item.name}}`.

### Tasks

What is to happen each time, such as a deployment, goes to `tasks/NAME.toml`:

```toml
# tasks/deploy.toml
hosts = ["tag:web"]             # names of hosts or tag:NAME
serial = 1                      # so many at the same time, and an end at the first failure

[vars]
version = "main"

[[local]]                       # on this computer, once, before any server
command = ["npm", "run", "build"]

[[step]]
directory = "/srv/app"
source = "dist"
owner = "app"

[[step]]
restart = "app"
```

```
puyrig run deploy                       # on all of its hosts
puyrig run deploy web1 --set version=2  # on one of them
puyrig run deploy --plan                # only show it
```

- The steps are those of the roles, but commands need no condition, and their output is shown. `start`, `stop`, `restart` and `reload`
  of a service are only for tasks. The steps in `puyrig.toml` are not part of a task.
- `[[local]]` takes `command` and `shell`, with `dir` in the project, `env` and `stdin`. When one fails, no server is touched. What it
  makes may be the `source` of a step.
- `--local` runs the task on this computer instead of hosts.

### Secrets

```toml
[secrets]
db_password = { env = "DB_PASSWORD" }
api_token = { command = ["pass", "api/token"] }
tls_key = { file = "secrets/tls.key" }        # keep it out of the repository
other = { prompt = "Password of the database" }  # asks for it
```

`{ secret = "db_password" }` takes the place of a text in `env` and `stdin` of a command, and in `value` of `debconf`. puyrig shows
`***` for it, also in the output of programs, unless they change it, as base64 does. A server gets only those that its steps use, and
does not keep them. With `sudo puyrig ... --local`, use `sudo --preserve-env=DB_PASSWORD`.

### Exit codes

| Code | Meaning |
| --- | --- |
| 0 | success |
| 1 | a step failed |
| 2 | a mistake in the project or the arguments; nothing was changed |
| 3 | a server could not be reached, and nothing else failed |
| 4 | `plan --fail-on-change` has found something to change |

## Development

puyrig is written in Object Pascal ([Puy](https://github.com/puy-lang/puy)). Only to build it you need Puy 0.4.0:

```
curl -fsSL https://github.com/puy-lang/puy/releases/download/v0.4.0/install.sh | PUY_VERSION=0.4.0 sh
./build.sh                  # dist/puyrig, with the programs for the servers in it
```

```
puy fmt
puy test
tests/e2e.sh                # sets up containers; needs Docker
tests/e2e-ssh.sh            # several containers through SSH, and tasks
tests/e2e-system.sh         # the same with systemd, packages and services
tests/e2e-windows.sh        # an Ubuntu in WSL from Windows; only for CI
tests/e2e-macos.sh          # as much of SSH as goes without a Linux; only for CI
tests/e2e-dev.sh            # examples/dev in a real virtual machine; needs KVM and puyvisor
```

The [design](docs/design.md), the [decisions](docs/reports/DECISIONS.md) and the [report](docs/reports/REPORT.md) on how practical Puy is
for this are in Japanese.
