# Sandboxed OpenCode (`opencode-sbx`)

OpenCode agents run in a nono sandbox, each on its own isolated copy of a project. Your checkout is untouched until you land a branch.

## Files

- `../dev.nix` — installs `nono`, `opencode-sbx`, `opencode-land`, the nono profiles, the `worker` agent, and the OpenCode V2 permission rules.
- `profile.json` — `--net open` / `--net off` nono profile: Landlock + seccomp, isolated mounts (private `/tmp`, socket masks), pathname AF_UNIX mediation.
- `profile-strict.json` — `--net strict` profile: same filesystem boundary plus its own network namespace and domain-allowlist proxy.
- `../opencode/plugins/subagent-worktree.ts` — puts `worker` subagents in their own git worktrees.
- `../opencode/plugins/codemode-tool-index.ts` — existing Code Mode tool index plugin.

## Setup

```bash
sudo nixos-rebuild switch   # or your usual rebuild
```

## Quick start

From inside any git project:

```bash
cd ~/Projects/myapp
opencode-sbx fix-login
```

Or point at any directory, including ones outside `~/Projects` and non-git directories:

```bash
opencode-sbx fix-nix --from /etc/nixos
opencode-sbx --from /etc/nixos fix-nix     # flags may precede the agent id
```

Each agent lives under:

```text
~/agents/<project>__<hash-of-source-path>/<agent-id>/
├── repo/              # isolated copy (git clone + branch agent/<agent-id>, or plain copy)
├── repo.worktrees/    # subagent worktrees (created by the worker plugin)
├── scratch/           # agent scratch + TMPDIR
├── scratch/tmp/       # TMPDIR (writable/executable; Bun extracts OpenTUI .so here)
├── state/             # per-agent XDG config/data/cache/state, own OpenCode DB/server
└── meta               # source, branch, base commit
```

Re-running with the same agent id resumes the existing agent. The path is printed at launch.

## Flags

```text
opencode-sbx <agent-id> [--from <path>] [--net open|strict|off] [--shell] [opencode args...]
```

| Flag | Purpose |
|---|---|
| `--from <path>` | Source directory or repo; defaults to the git repo containing `$PWD` (or `$PWD` itself if not git) |
| `--net open` | Default; unrestricted egress, filesystem still sandboxed |
| `--net strict` | Egress through a domain-allowlist proxy; Splash host added automatically |
| `--net off` | No outbound network (`--block-net`) |
| `--shell` | Open interactive bash inside the same sandbox instead of OpenCode. With no agent id, defaults to agent `shell` |
| `--sync-auth` | Re-import the host's stored OpenCode credentials into this agent even if it already has credentials |
| `--` | Stop launcher flags; remaining arguments go to `opencode` |

Examples:

```bash
opencode-sbx --shell                        # shell using agent "shell"
opencode-sbx fix-login --shell              # shell inside fix-login's sandbox
opencode-sbx fix-login --net strict         # TUI with proxy allowlist
opencode-sbx fix-login --net off            # no network
opencode-sbx fix-login run "fix the tests"  # non-interactive opencode run
```

`opencode-sbx` adds `--standalone` automatically for interactive/run commands so each agent gets its own OpenCode server (and state/DB) rather than the shared host background service. Host-only subcommands (`serve`, `auth`, `service`, `plugin`, etc.) are passed through without it.

## Dirty trees and uncommitted files

If the source git tree is dirty at creation time, the launcher copies into the clone **working tree only**:

- tracked changes (`git diff HEAD --binary` applied without committing or staging),
- untracked files respecting `.gitignore` (`git ls-files -z --others --exclude-standard`),
- ignored files listed literally in `.worktreeinclude` at the repo root (copied even if the rest of the tree is clean, so `.env` / project credentials can be handed to the agent; directories are copied recursively).

Nothing is committed or staged: the clone starts in the same dirty/untracked state as your working tree, and your source repo is never modified. The overlay is taken once at agent creation; later source edits do not propagate into an existing agent. Only commits the agent actually makes are landed — uncommitted files stay uncommitted unless the agent explicitly stages/commits them.

`git commit` works inside the sandbox: the agent clone's local git config sets `commit.gpgsign=false` and `tag.gpgsign=false` (the sandbox cannot reach your GPG secret key/agent). Sign commits on the host when landing/merging if wanted.

## Credentials

OpenCode v2 stores credentials in its data directory (`~/.local/share/opencode/opencode.db` on the host), not in a standalone auth file. Each agent has its own state/data DB, so the launcher seeds it from the host on launch:

- Before overriding `XDG_*` for the sandbox, the launcher runs the host's `opencode auth export`.
- If the agent's own `opencode auth list --standalone` shows no stored credentials, the launcher imports that export into the agent's state with `opencode auth import --standalone` (temporary export file is mode 600 and removed immediately).
- This copies **all** stored host OpenCode credentials (e.g. OpenCode Go, kaneo), not just one provider.
- Use `--sync-auth` to re-import when you log in/out or switch accounts on the host; otherwise existing agents keep their own copy (including refreshed tokens).
- The strict allowlist includes `opencode.ai` / `*.opencode.ai` so OpenCode Go works under `--net strict`.

Credentials live in the per-agent `state/data/opencode/opencode.db` (mode 600, writable by that agent — it needs them to make model calls).

## Peeking while an agent works

The agent's clone is a normal host directory:

```bash
codium $(opencode-pwd fix-login)              # repo path for codium
opencode-pwd fix-login                         # print repo path
opencode-pwd --root fix-login                  # print whole agent root
opencode-pwd --from ~/Projects/myapp fix-login # when not cwd'ing into the source
git -C $(opencode-pwd fix-login) status
git -C $(opencode-pwd fix-login) diff
```

`opencode-pwd` resolves the same source/hash/agent-root logic as `opencode-sbx`; it errors if the agent doesn't exist.

Inspect read-only while the agent runs; don't edit the clone from the host concurrently.

To inspect from inside the sandbox:

```bash
opencode-sbx fix-login --shell
```

Inside you can check `pwd`, `id`, `ls /tmp`, `touch /tmp/probe`, `env | grep XDG`, `git status`, and `curl ...`.

- `$HOME` is denied; only the agent root (repo, repo.worktrees, scratch, state), `/tmp`, read-only `/nix/store`/toolchains, `/etc/profiles`, Nix daemon socket, and runtime base paths are available.
- `/tmp` is a private, readable/writable tmpfs per sandbox (empty on start; writes never appear on the host).
- `/run/user/<uid>`, `/run/dbus`, `/run/docker.sock`, containerd/libvirt/systemd-private and similar IPC endpoints are masked by `isolate.mounts`.
- `linux.af_unix_mediation = "pathname"` adds default-deny for AF_UNIX pathname sockets; only `filesystem.unix_socket` grants (currently the Nix daemon socket) are allowed.
- `$TMPDIR` points at `<agent>/scratch/tmp` (not `/tmp`) so large temp/build files go to disk and Bun can always extract/`dlopen` its embedded OpenTUI `.so` (`/$bunfs` fallback otherwise fails).
- Network: `--net strict` gets a private network namespace + loopback and can only reach allowlisted domains through nono's proxy; `--net off` blocks outbound connections.

## Getting work back (`opencode-land`)

Ask the agent to commit its work inside its clone, then:

```bash
opencode-land fix-login --dry-run                  # preview by agent id
opencode-land fix-login
opencode-land --from ~/Projects/myapp fix-login    # when id exists in several projects
# Full agent root paths still work too:
opencode-land ~/agents/myapp__<hash>/fix-login
```

Without `--from`, an agent id is looked up under `$OPENCODE_AGENTS_ROOT` (default `~/agents`) and must match exactly one agent; otherwise the command lists the candidates and asks for `--from` or a full path. When run from the source project, that project's agent is preferred.

List all agents for a source (including old pre-hash agent paths whose meta points at the same source) with commit count and dirty/clean state:

```bash
opencode-land --list
opencode-land --list --from /etc/nixos
```

`opencode-land`:

1. creates a scratch worktree at your target branch (`--target <branch>`, default current branch of source repo),
2. fetches the agent branch and cherry-picks only the agent's commits after the base commit (older agents that still have a snapshot commit have it skipped),
3. leaves the result on a new branch `land/<agent-id>` in your source repo,
4. never touches your source working tree.

Then review and merge yourself:

```bash
git -C ~/Projects/myapp log --stat main..land/fix-login
git -C ~/Projects/myapp merge land/fix-login
```

Options: `--from <source-dir>`, `--target <branch>`, `--dry-run`, `--purge` (delete the agent root after successful landing). If the cherry-pick conflicts, the source tree stays untouched and the scratch worktree (`<agent>/scratch/landing`) remains for inspection. If `land/<agent-id>` already exists, delete it before re-landing.

Non-git sources are copied wholesale; `opencode-land` refuses them (diff/copy manually).

## Parallel agents

Launch independent agent ids from the same source:

```bash
opencode-sbx issue-101
opencode-sbx issue-102
```

Each gets its own clone/branch, OpenCode state/DB/standalone server, scratch, and sandbox (`--net strict` also its own network namespace). They never share mutable files. Land each separately (`land/issue-101`, `land/issue-102`) and resolve conflicts in your own checkout.

## Subagents

The `worker` agent in `dev.nix` is a subagent with `question` and nested `subagent` denied. When the parent uses `worker`, `subagent-worktree.ts`:

- creates a git worktree at `<agent-root>/repo.worktrees/worker-<id>/` on branch `worktree-worker-<id>`,
- bases it on the parent clone's `HEAD` and copies the parent's uncommitted/ignored files into the worktree working tree, left uncommitted (same overlay rule as the launcher; no snapshot commit),
- moves the child session into that worktree and tells it where to work,
- denies edits/shell commands targeting the parent checkout,
- reports the path/branch to the parent; removes the worktree if the child made no changes, keeps it (with branch) if it committed.

Subagents share the parent's OS sandbox (no separate sandbox per child), but have separate checkouts/branches. The parent merges the worker branch into its branch (from `<agent-root>/repo`) when ready, or you can inspect/merge the worktree manually before landing the agent.

## Rebuild behavior / misc

- Home-manager re-seeds per-agent config on each launch: per-agent `state/config/opencode/opencode.json` links directly to its `/nix/store` target, and `plugins/` is a real directory of symlinks to store targets (files not in `/nix/store` are copied). This avoids pointing the sandbox at the un-granted host `~/.config/opencode` directory.
- The launcher resolves the source repo from `$PWD` unless `--from` is given; agent root includes an 8-char hash of the source path, so identically named repos in different locations don't collide.
- Linux-only packages/profiles; macOS hosts skip `nono`, `opencode-sbx`, `opencode-land`, and the profile config files.
- `opencode-sbx` shell exits can report a harmless `IPC denial: /run/nscd/socket` diagnostic (NSS falls back to `/etc/passwd`).
