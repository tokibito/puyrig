# CLAUDE.md

puyrig brings servers into the state that a project describes, written in Object Pascal (Puy). It is a general tool: what gets
installed is up to the project, and names of products such as Docker or MySQL have no place in the code.

## Commands

Puy is fixed at 0.4.0 in `puy.toml` (see the README for installing it).

```
puy fmt                             # format; CI runs `puy fmt --check`
puy test                            # unit tests; those of steps change only a temporary directory
puy build puyrig -o dist/puyrig     # quick, but only for --local
./build.sh [TARGET] [FILE]          # with the programs for the targets in it, which SSH needs
tests/install.sh                    # install.sh with a made-up release; tests/install.ps1 on Windows
tests/e2e.sh [IMAGE...]             # sets up containers with examples/files, twice; needs Docker
tests/e2e-system.sh [IMAGE...]      # with systemd and examples/app: packages, services, users
tests/e2e-ssh.sh                    # containers of four systems through SSH
tests/e2e-dev.sh                    # examples/dev in a virtual machine; needs KVM and puyvisor
```

- **Run `puy build` as well before a push.** `puy test` does not compile units that no test uses.
- Do not say that a step "works" before it has run twice on a real Debian or Ubuntu, with no change the second time.
- Do not run `apply` on a computer that is in use.

## Layout

- `src/Puyrig.*.pas`: `Cli` (commands) → `Project` (reads and checks the files) → `Runner` (goes through the steps) → the steps,
  which descend from `TStep` in `Steps`: `Files`, `Download`, `Apt`, `Services`, `Accounts`, `Regional`, `Commands` → `IPlatform` in `Platform`, with `Linux` behind it. `Host` chooses it.
- `Fields` reads the items of a step and collects what is wrong with them, `Lines` finds their lines.
- Through SSH: `Cli` → `Fleet` (several hosts, and what to show) → `Remote` (one host: the script that starts puyrig there, passwords,
  files) → `Transport` (`ssh`). `Agent` is the other end, which does the same as `--local`. They talk by `Wire`. `Project.Pack` sends only
  what one host needs, never the names of others.
- A task (`tasks/NAME.toml`) is a role with `IsTask`: its commands need no condition, and it may have `[[local]]` steps and
  `TActionStep`s (`restart` and so on).
- `State` is what puyrig keeps on the target, only for what cannot be seen there. `Secrets` fetches and hides passwords.
- `install.sh`, `install.ps1`: users run them straight from `main`, so a merge publishes them at once. The names in the archives come
  from `.github/workflows/release.yml`; change them together.
- `examples/`: projects that work as they are. The e2e tests use them.
- `docs/design.md`: the design, also of what is not built yet. `docs/todo/`: open tasks, one file each.
- `docs/reports/`: decisions, problems of Puy, and the assessment of Puy.

## Adding a kind of step

1. A descendant of `TStep`: `Read` takes the items and says what is wrong, `Check` finds the differences and changes nothing, `Apply`
   changes. `Runner` calls `Check` again after `Apply`, and once more at the end.
2. Its name in `Kinds` and `NewStep` of `Project`.
3. A test that runs it twice (`Settles` in `tests/Puyrig.Runner_test.pas`), and a step in an example.

## Notes on Puy

- Puy is not the same as Delphi or Free Pascal. Do not write APIs from memory; check with `puy doc <unit or name>`,
  `puy help diff <word>` and `puy explain <error code>`.
- `TCommand.Input` is only for `Output` and `Status`, not for `Spawn`.
- There is no conditional compilation by system. Check `TOSVersion` at run time.

## CI

- Pull requests run only on Linux: the unit tests, and the e2e tests on x86_64 and arm64, with a virtual machine for `examples/dev`. A pull
  request that changes only `*.md` runs nothing.
- Windows and macOS are only started by hand, as their computers at GitHub are often short. After changing one of these, start the
  workflow on the branch, and wait for it before the merge:

  | Changed | Workflow |
  | --- | --- |
  | `Transport`, `Remote`, `Fleet`, `Terminal`, paths or files on the side of the user | `E2E with Windows`, and `E2E with macOS` |
  | `install.ps1`, `tests/install.ps1` | `E2E with Windows` |
  | `install.sh`, `build.sh` | both |
  | `release.yml` | `Release`, which publishes nothing when it is started by hand |

- There is only one Mac at a time for us. Do not run `E2E with macOS` and `Release` together; a job that gets no Mac is cancelled after
  15 minutes, without a notice.

## Releases

A tag `v*` starts `Release`, which publishes the archives at once. Push one only when the owner has asked for that release. Before that,
set `version` in `puy.toml` and `AppVersion` in `Common` to the new version.

## Rules

- A mistake in a project has to be found before the first change, and is named with its file and line (`TFields.Wrong`).
- Never print a secret, or the contents of a file that others may not read. Never put one into the arguments of a program.
- Run other programs with `Ask`, `TryAsk` and `Tell` of `Commands`, and apt with `Apt`, whose output goes to a file so that Ctrl+C does
  not stop dpkg half way.
- Write files with `ReplaceFile`, so that nobody sees half of one.
- Raise `EPuyrig` for failures that the user sees, and say what to do next.
- Pass text from files and other programs through `PlainText` before showing it.
- No names of real hosts, keys or passwords in the repository.
- Comments give only reasons that the code does not show.

## Documents

- The README, this file, code comments, messages of the program and commit messages are in English. The documents in `docs/` and the
  descriptions of pull requests are in Japanese.
- Update the README when behavior changes. Write only what has been confirmed there.
- Read `docs/reports/DECISIONS.md` before changing how something works. Add new decisions at the end with the next number (`D-nn`).
- Record problems of Puy in `docs/reports/FRICTION.md` (`F-nn`) with code to reproduce them.
- When a task in `docs/todo/` is done, delete its file, and its line in `docs/todo/README.md`, in the same pull request.
