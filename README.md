# puyrig

Brings servers into the state that you describe, as a single program without anything to install on them. Written in Object Pascal
([Puy](https://github.com/puy-lang/puy)).

> [!WARNING]
> **Under construction.** So far it only sets up the computer it runs on (`--local`), and only files and commands. SSH, packages and
> services come next. There is no release yet.

- You write how things should be, and puyrig finds out what is missing and changes only that. The second run changes nothing.
- `plan` shows the changes, with the difference of files, before anything happens.
- Mistakes in the description are found before the first change, with the file and the line.
- What would change something at every run is an error: a command without a condition, or two steps that undo each other.

## Trying it

puyrig sets up Debian and Ubuntu, on x86_64 and arm64. Tried in containers of Debian 12, Debian 13 and Ubuntu 24.04 on x86_64.

Install Puy 0.4.0 and build the program:

```
curl -fsSL https://github.com/puy-lang/puy/releases/download/v0.4.0/install.sh | sh
puy build puyrig -o dist/puyrig
```

Describe the computer in `puyrig.toml`:

```toml
[vars]
domain = "example.com"

[[step]]
directory = "/etc/app"

[[step]]
file = "/etc/app/app.conf"
content = "domain = {{domain}}\n"
mode = "0644"
```

```
puyrig check                    # look for mistakes
sudo puyrig plan --local        # what would change
sudo puyrig apply --local       # change it
```

[examples/files](examples/files) has more. Try it in a virtual machine, such as one of [puyvisor](https://github.com/tokibito/puyvisor).

## The project

| File | Contents |
| --- | --- |
| `puyrig.toml` | `[vars]`, `[hosts.NAME]`, and `[[step]]` for all hosts |
| `puyrig.local.toml` | `[vars]` and `[hosts.NAME]` that only you have; add it to `.gitignore` |
| `roles/NAME.toml` | `[vars]` and `[[step]]` of a role, for `apply --local NAME` |

Steps run in the order in which they are written, those of `puyrig.toml` first. puyrig stops at the first that fails; correct the cause
and run it again. A step that you take out of the project leaves on the computer what it has made: use `state = "absent"` to remove it.

### Steps

| Step | Items |
| --- | --- |
| `file = "/path"` | `content` or `source`; `template`, `owner`, `group`, `mode` |
| `block = "/path"` | a few lines in a file that exists: `name`, `content` or `source`; `template`, `comment` (`#`) |
| `directory = "/path"` | `source` to copy a directory of the project; `owner`, `group`, `mode` |
| `link = "/path"` | `target` |
| `command = ["program", "argument"]` | one of `creates`, `unless`, `only_if`, or `always = true`; `dir`, `env`, `stdin`, `run_as` |
| `shell = "script"` | the same; it stops at the first line that fails |

- `state = "absent"` removes a file, block, directory or link. A directory has to be empty, unless there is `recursive = true`.
- What you leave out of `owner`, `group` and `mode` stays as it is. New files get `0644`, new directories `0755`.
- `directory` with `source` does not remove what else is in the directory. Files that you may execute get `0755`, others `0644`.
- `creates` is a path, `unless` and `only_if` are for the shell. A command runs only if there is no `creates`, `unless` fails and
  `only_if` succeeds, and afterwards that must no longer be so. `plan` runs `unless` and `only_if`, too, so they must not change
  anything.
- The difference of a file that others may not read is not shown.

### Variables and conditions

- `{{name}}` stands for a variable, in all texts and in files with `template = true`. `{{` with anything but a name stays as it is.
- The target adds `os`, `family` (`debian`), `distro` (`ubuntu`), `version` (`24.04`), `codename` (`noble`) and `arch` (`amd64` or
  `arm64`).
- The strongest value counts: `--set NAME=VALUE`, then the host, `puyrig.local.toml`, `puyrig.toml`, and last the role. `vars` in a step
  are stronger than all of these.
- `{ amd64 = "x86_64", arm64 = "aarch64" }` as a value takes the one for the target.
- `when = { distro = "ubuntu", version = ["22.04", "24.04"] }` leaves the step out where this is not so.
- `each = ["a", "b"]` repeats a step with `{{item}}`; with tables such as `{ name = "a" }`, use `{{item.name}}`.

### Exit codes

| Code | Meaning |
| --- | --- |
| 0 | success |
| 1 | a step failed |
| 2 | a mistake in the project or the arguments; nothing was changed |
| 4 | `plan --fail-on-change` has found something to change |

## Development

```
puy fmt
puy test
tests/e2e.sh        # sets up containers; needs Docker
```

The [design](docs/design.md), the [decisions](docs/reports/DECISIONS.md) and the [report](docs/reports/REPORT.md) on how practical Puy is
for this are in Japanese.
