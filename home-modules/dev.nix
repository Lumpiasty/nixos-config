{ config, lib, pkgs, osConfig, ... }:

let
  # Home Manager's enableMcpIntegration currently emits OpenCode's deprecated
  # flat `mcp.<name>` layout. Emit the V2 `mcp.servers` shape ourselves, keeping
  # Code Mode enabled for MCP tools; the codemode-tool-index plugin makes their
  # names and descriptions visible to the model immediately.
  opencodeMcpServer = server:
    if server.url != null then
      {
        type = "remote";
        inherit (server) url;
      }
      // lib.optionalAttrs (server.headers != { }) { inherit (server) headers; }
    else
      {
        type = "local";
        command = [ server.command ] ++ server.args;
      }
      // lib.optionalAttrs (server.env != { }) {
        environment = lib.hm.mcp.renderEnv (p: "{file:${p}}") server.env;
      };

  # Sandboxed OpenCode launcher (Linux only). See
  # home-modules/opencode-sandbox/profile*.json for the nono profiles.
  # Each agent gets its own isolated copy of the source tree under
  # $OPENCODE_AGENTS_ROOT/<project>__<source-hash>/<agent-id>/ plus per-agent
  # XDG state and a scratch dir, and runs as `opencode --standalone` inside a
  # nono sandbox. Git sources are cloned (dirty state overlaid as a throwaway
  # snapshot commit, stripped again by opencode-land); non-git sources are
  # copied wholesale. Works from any directory, not just ~/Projects.
  opencodeSbx = pkgs.writeShellScriptBin "opencode-sbx" ''
    set -euo pipefail

    usage() {
      echo "Usage: opencode-sbx <agent-id> [--from <path>] [--net open|strict|off] [--shell] [--sync-auth] [opencode args...]" >&2
      echo "Source defaults to the git repo containing the current directory," >&2
      echo "or the current directory itself if it is not a git repo. The agent" >&2
      echo "gets an isolated copy under \$OPENCODE_AGENTS_ROOT (default: \$HOME/agents)." >&2
      echo "--net open (default) leaves egress unrestricted; --net strict uses" >&2
      echo "the domain allowlist proxy; --net off blocks outbound network." >&2
      echo "--shell opens an interactive bash inside the same sandbox instead of opencode." >&2
      echo "--sync-auth re-imports the host's stored OpenCode credentials into the agent." >&2
      echo "Re-running with the same agent-id resumes the existing agent." >&2
      exit 2
    }

    # Flags may come before or after the agent-id; the first positional
    # that is not a flag is the agent-id, the rest are opencode args.
    # `opencode-sbx --shell` with no agent-id defaults to agent "shell".
    FROM=""
    NET_MODE=open
    SHELL_MODE=0
    SYNC_AUTH=0
    AGENT_ID=""
    OPENC_ARGS=()
    while [ $# -gt 0 ]; do
      case "$1" in
        --from) FROM=$2; shift 2 ;;
        --net)
          case "$2" in open | strict | off) NET_MODE=$2 ;; *) echo "opencode-sbx: bad --net mode: $2" >&2; exit 2 ;; esac
          shift 2 ;;
        --shell) SHELL_MODE=1; shift ;;
        --sync-auth) SYNC_AUTH=1; shift ;;
        --) shift; OPENC_ARGS+=("$@"); break ;;
        -*)
          if [ -z "$AGENT_ID" ]; then
            echo "opencode-sbx: unknown option before agent-id: $1" >&2; usage
          fi
          OPENC_ARGS+=("$1"); shift ;;
        *)
          if [ -z "$AGENT_ID" ]; then AGENT_ID=$1; else OPENC_ARGS+=("$1"); fi
          shift ;;
      esac
    done
    if [ -z "$AGENT_ID" ]; then
      if [ "$SHELL_MODE" -eq 1 ]; then AGENT_ID=shell; else usage; fi
    fi
    case "$AGENT_ID" in
      *[!A-Za-z0-9._-]* | "" | "." | "..") echo "opencode-sbx: bad agent-id: $AGENT_ID" >&2; exit 2 ;;
    esac

    if [ -n "$FROM" ]; then
      if [ ! -d "$FROM" ]; then echo "opencode-sbx: --from is not a directory: $FROM" >&2; exit 1; fi
      SRC=$(cd "$FROM" && pwd -P)
    else
      SRC=$PWD
    fi
    if SRC_ROOT=$(git -C "$SRC" rev-parse --show-toplevel 2>/dev/null); then
      IS_GIT=1
    else
      IS_GIT=0
      SRC_ROOT=$SRC
    fi
    PROJECT=$(basename "$SRC_ROOT")
    # Disambiguate same-named repos in different locations by source path.
    SRC_HASH=$(printf %s "$SRC_ROOT" | sha256sum | cut -c1-8)
    AGENTS_ROOT="''${OPENCODE_AGENTS_ROOT:-$HOME/agents}"
    AGENT_ROOT="$AGENTS_ROOT/''${PROJECT}__''${SRC_HASH}/$AGENT_ID"
    REPO="$AGENT_ROOT/repo"
    SCRATCH="$AGENT_ROOT/scratch"
    STATE="$AGENT_ROOT/state"
    WORKTREES="$AGENT_ROOT/repo.worktrees"
    mkdir -p "$WORKTREES" "$SCRATCH/tmp"

    if [ -d "$REPO" ] && [ -f "$AGENT_ROOT/meta" ]; then
      echo "opencode-sbx: resuming agent $AGENT_ID ($REPO)"
    else
      mkdir -p "$AGENT_ROOT" "$SCRATCH" "$STATE"
      BASE_SHA=none
      SNAPSHOT=none
      BRANCH=none
      if [ "$IS_GIT" -eq 1 ]; then
        git clone --no-hardlinks "$SRC_ROOT" "$REPO"
        BRANCH="agent/$AGENT_ID"
        git -C "$REPO" checkout -q -b "$BRANCH"
        BASE_SHA=$(git -C "$REPO" rev-parse HEAD)

        OVERLAY=0
        if [ -n "$(git -C "$SRC_ROOT" status --porcelain)" ]; then
          OVERLAY=1
          # Copy the source tree's uncommitted state into the clone working
          # tree only: leave it dirty/untracked, never commit it. Landing
          # cherry-picks only commits the agent makes after HEAD (base).
          patch_file="$AGENT_ROOT/dirty.patch"
          git -C "$SRC_ROOT" diff HEAD --binary > "$patch_file"
          if [ -s "$patch_file" ]; then
            git -C "$REPO" apply "$patch_file"
          fi
          rm -f "$patch_file"
          # Untracked files (respecting .gitignore).
          while IFS= read -r -d "" f; do
            mkdir -p "$REPO/$(dirname "$f")"
            cp -- "$SRC_ROOT/$f" "$REPO/$f"
          done < <(git -C "$SRC_ROOT" ls-files -z --others --exclude-standard)
        fi
        # Gitignored files listed in .worktreeinclude (literal paths only),
        # copied even if the rest of the tree is clean (e.g. project creds).
        if [ -f "$SRC_ROOT/.worktreeinclude" ]; then
          while IFS= read -r line; do
            case "$line" in "" | \#*) continue ;; esac
            if [ -e "$SRC_ROOT/$line" ]; then
              OVERLAY=1
              mkdir -p "$REPO/$(dirname "$line")"
              cp -a -- "$SRC_ROOT/$line" "$REPO/$line"
            fi
          done < "$SRC_ROOT/.worktreeinclude"
        fi
        if [ "$OVERLAY" -eq 1 ]; then
          echo "opencode-sbx: copied parent's uncommitted/ignored state into the clone working tree (not committed)"
        fi
      else
        cp -a -- "$SRC_ROOT/." "$REPO/"
        echo "opencode-sbx: non-git source: copied $SRC_ROOT wholesale (opencode-land does not apply)"
      fi

      cat > "$AGENT_ROOT/meta" <<EOF
    source=$SRC_ROOT
    project=$PROJECT
    agent=$AGENT_ID
    git=$IS_GIT
    branch=$BRANCH
    base=$BASE_SHA
    snapshot=$SNAPSHOT
    created=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    EOF
      echo "opencode-sbx: created agent $AGENT_ID ($REPO)"
      [ "$BRANCH" != none ] && echo "opencode-sbx: branch $BRANCH"
    fi

    # Agent commits stay possible inside the sandbox: the host's global git
    # config enables GPG signing, but the sandbox cannot reach the secret
    # key/agent. Disable signing in this clone's local config (sign on
    # landing/merge on the host instead).
    if [ -d "$REPO/.git" ]; then
      git -C "$REPO" config commit.gpgsign false
      git -C "$REPO" config tag.gpgsign false
    fi

    # Per-agent config: read-only links to the declarative global config,
    # plus a writable service.json of its own. Resolve symlinks: the host
    # ~/.config/opencode directory is not granted to the sandbox, but its
    # targets in /nix/store are, so link straight to those (copy anything
    # that is not in the store).
    CFG="$STATE/config/opencode"
    mkdir -p "$STATE"/{data,state,cache,config}/opencode
    for f in opencode.json cli.json tui.json; do
      if [ -e "$HOME/.config/opencode/$f" ]; then
        t=$(readlink -f "$HOME/.config/opencode/$f")
        case "$t" in
          /nix/store/*) ln -sfn "$t" "$CFG/$f" ;;
          *) cp -a -- "$t" "$CFG/$f" ;;
        esac
      fi
    done
    rm -rf "$CFG/plugins"
    if [ -d "$HOME/.config/opencode/plugins" ]; then
      mkdir -p "$CFG/plugins"
      for f in "$HOME/.config/opencode/plugins"/*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        t=$(readlink -f "$f")
        name=$(basename "$f")
        case "$t" in
          /nix/store/*) ln -sfn "$t" "$CFG/plugins/$name" ;;
          *) cp -a -- "$t" "$CFG/plugins/$name" ;;
        esac
      done
    fi

    # Per-agent OpenCode credentials: import the host's stored credentials
    # into the agent's own state DB when it has none yet (or when
    # --sync-auth is given). Before XDG overrides, so the export reads host
    # auth; the import runs against the agent's XDG state with --standalone.
    agent_has_auth() {
      XDG_DATA_HOME="$STATE/data" XDG_STATE_HOME="$STATE/state" \
      XDG_CACHE_HOME="$STATE/cache" XDG_CONFIG_HOME="$STATE/config" \
        timeout 20 opencode auth list --standalone 2>/dev/null | grep -q 'stored'
    }
    if [ "$SYNC_AUTH" -eq 1 ] || ! agent_has_auth; then
      auth_tmp=$(mktemp)
      chmod 600 "$auth_tmp"
      if timeout 30 opencode auth export > "$auth_tmp" 2>/dev/null && [ -s "$auth_tmp" ]; then
        XDG_DATA_HOME="$STATE/data" XDG_STATE_HOME="$STATE/state" \
        XDG_CACHE_HOME="$STATE/cache" XDG_CONFIG_HOME="$STATE/config" \
          timeout 30 opencode auth import --standalone "$auth_tmp" >/dev/null 2>&1 || true
      fi
      rm -f "$auth_tmp"
    fi

    export XDG_DATA_HOME="$STATE/data"
    export XDG_STATE_HOME="$STATE/state"
    export XDG_CACHE_HOME="$STATE/cache"
    export XDG_CONFIG_HOME="$STATE/config"
    # TMPDIR must be writable+executable: Bun extracts OpenTUI's embedded
    # .so there and dlopens it (otherwise it falls back to /$bunfs and the
    # TUI fails). Point it at the agent's scratch dir; /tmp itself is a
    # private tmpfs from the profiles' isolate.mounts.
    export TMPDIR="$SCRATCH/tmp"
    mkdir -p "$TMPDIR"

    PROFILE="''${OPENCODE_SBX_PROFILE:-$HOME/.config/nono/profiles/opencode-sbx.json}"
    if [ "$NET_MODE" = strict ]; then
      PROFILE="''${OPENCODE_SBX_STRICT_PROFILE:-$HOME/.config/nono/profiles/opencode-sbx-strict.json}"
    fi
    if [ ! -f "$PROFILE" ]; then
      echo "opencode-sbx: nono profile not found: $PROFILE" >&2
      echo "opencode-sbx: rebuild home-manager (the profile is installed by dev.nix)" >&2
      exit 1
    fi

    cd "$REPO"
    if [ "$SHELL_MODE" -eq 1 ]; then
      echo "opencode-sbx: opening bash inside the sandbox for agent $AGENT_ID in $REPO (net: $NET_MODE)"
      case "$NET_MODE" in
        strict)
          exec ${pkgs.nono}/bin/nono run --profile "$PROFILE" \
            --allow-cwd --allow "$SCRATCH" --allow "$WORKTREES" \
            --allow-domain "''${OPENCODE_SPLASH_HOST:-100.96.188.75}" \
            -- bash --norc --noprofile -i ;;
        off)
          exec ${pkgs.nono}/bin/nono run --profile "$PROFILE" \
            --allow-cwd --allow "$SCRATCH" --allow "$WORKTREES" --block-net \
            -- bash --norc --noprofile -i ;;
        *)
          exec ${pkgs.nono}/bin/nono run --profile "$PROFILE" \
            --allow-cwd --allow "$SCRATCH" --allow "$WORKTREES" \
            -- bash --norc --noprofile -i ;;
      esac
    fi

    # Standalone per agent, unless this is a host-only subcommand.
    first=""
    if [ ''${#OPENC_ARGS[@]} -gt 0 ]; then first=''${OPENC_ARGS[0]}; fi
    case "$first" in
      serve | auth | upgrade | uninstall | plugin | models | stats | api | \
      session | service | machine | pair | debug | acp | reload)
        ;;
      *)
        has_standalone=0
        for a in "''${OPENC_ARGS[@]}"; do [ "$a" = --standalone ] && has_standalone=1; done
        [ "$has_standalone" -eq 0 ] && OPENC_ARGS+=(--standalone)
        ;;
    esac

    echo "opencode-sbx: launching sandboxed opencode in $REPO (net: $NET_MODE)"
    echo "opencode-sbx: peek with: codium $REPO"
    if [ -f "$AGENT_ROOT/meta" ] && grep -q '^git=1' "$AGENT_ROOT/meta"; then
      echo "opencode-sbx: land with:  opencode-land --from \"$SRC_ROOT\" $AGENT_ID"
    fi
    case "$NET_MODE" in
      strict)
        exec ${pkgs.nono}/bin/nono run --profile "$PROFILE" \
          --allow-cwd --allow "$SCRATCH" --allow "$WORKTREES" \
          --allow-domain "''${OPENCODE_SPLASH_HOST:-100.96.188.75}" \
          -- opencode "''${OPENC_ARGS[@]}" ;;
      off)
        exec ${pkgs.nono}/bin/nono run --profile "$PROFILE" \
          --allow-cwd --allow "$SCRATCH" --allow "$WORKTREES" --block-net \
          -- opencode "''${OPENC_ARGS[@]}" ;;
      *)
        exec ${pkgs.nono}/bin/nono run --profile "$PROFILE" \
          --allow-cwd --allow "$SCRATCH" --allow "$WORKTREES" \
          -- opencode "''${OPENC_ARGS[@]}" ;;
    esac
  ''; 

  # Land an agent's branch into the source repo without the snapshot commit.
  # Cherry-picks only commits after the snapshot (or after the clone base)
  # onto the target branch in a scratch worktree, and leaves the result on a
  # new land/<agent-id> branch for review. Never touches the source working
  # tree; merge land/<agent-id> yourself when ready.
  opencodeLand = pkgs.writeShellScriptBin "opencode-land" ''
    set -euo pipefail

    usage() {
      echo "Usage: opencode-land <agent-id | agent-root> [--from <path>] [--target <branch>] [--dry-run] [--purge]" >&2
      echo "       opencode-land --list [--from <path>]" >&2
      echo "agent-id is resolved under \$OPENCODE_AGENTS_ROOT (default \$HOME/agents)." >&2
      echo "Pass --from <source-dir> or the full agent root if the id is ambiguous or not found." >&2
      echo "--list shows all agents for the current or --from source (including legacy paths)." >&2
      exit 2
    }

    FROM=""
    TARGET=""
    DRY_RUN=0
    PURGE=0
    LIST=0
    SPEC=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --from) FROM=$2; shift 2 ;;
        --target) TARGET=$2; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --purge) PURGE=1; shift ;;
        --list) LIST=1; shift ;;
        -h | --help) usage ;;
        -*)
          echo "opencode-land: unknown option: $1" >&2
          usage ;;
        *)
          if [ -z "$SPEC" ]; then SPEC=$1; shift
          else echo "opencode-land: unexpected argument: $1" >&2; usage
          fi ;;
      esac
    done

    AGENTS_ROOT="''${OPENCODE_AGENTS_ROOT:-$HOME/agents}"

    if [ "$LIST" -eq 1 ]; then
      if [ -n "$FROM" ]; then
        if [ ! -d "$FROM" ]; then echo "opencode-land: --from is not a directory: $FROM" >&2; exit 1; fi
        SRC=$(cd "$FROM" && pwd -P)
      else
        SRC=$PWD
      fi
      if SRC_ROOT=$(git -C "$SRC" rev-parse --show-toplevel 2>/dev/null); then :; else SRC_ROOT=$SRC; fi
      PROJECT=$(basename "$SRC_ROOT")
      SRC_HASH=$(printf %s "$SRC_ROOT" | sha256sum | cut -c1-8)
      SRC_DIR="$AGENTS_ROOT/''${PROJECT}__''${SRC_HASH}"
      LEGACY_DIR="$AGENTS_ROOT/$PROJECT"

      COUNT=0
      emit_agent() {
        d=$1
        id=$(sed -n 's/^agent=//p' "$d/meta" 2>/dev/null || true)
        [ -n "$id" ] || id=$(basename "$d")
        created=$(sed -n 's/^created=//p' "$d/meta" 2>/dev/null || true)
        [ -n "$created" ] || created=-
        branch=$(sed -n 's/^branch=//p' "$d/meta" 2>/dev/null || true)
        base=$(sed -n 's/^snapshot=//p' "$d/meta" 2>/dev/null || true)
        if [ -z "$base" ] || [ "$base" = none ]; then
          base=$(sed -n 's/^base=//p' "$d/meta" 2>/dev/null || true)
        fi
        commits=-
        state=no-repo
        if [ -d "$d/repo/.git" ]; then
          if [ -n "$branch" ] && [ "$branch" != none ] && [ -n "$base" ]; then
            if c=$(git -C "$d/repo" rev-list --count "$base..$branch" 2>/dev/null); then commits=$c; else commits='?'; fi
          fi
          if [ -n "$(git -C "$d/repo" status --porcelain 2>/dev/null || true)" ]; then state=dirty; else state=clean; fi
        fi
        printf '%-20s %-20s %-8s %-8s %s\n' "$id" "$created" "$commits" "$state" "$d"
        COUNT=$((COUNT + 1))
      }

      printf '%-20s %-20s %-8s %-8s %s\n' "AGENT" "CREATED" "COMMITS" "STATE" "PATH"
      shopt -s nullglob
      for d in "$SRC_DIR"/*; do
        if [ -d "$d" ] && [ -f "$d/meta" ]; then emit_agent "$d"; fi
      done
      # Older pre-hash layout: ~/agents/<project>/<agent-id>, only if its
      # meta source points at this same source.
      if [ -d "$LEGACY_DIR" ]; then
        for d in "$LEGACY_DIR"/*; do
          if [ -d "$d" ] && [ -f "$d/meta" ]; then
            legacy_source=$(sed -n 's/^source=//p' "$d/meta" 2>/dev/null || true)
            if [ "$legacy_source" = "$SRC_ROOT" ]; then emit_agent "$d"; fi
          fi
        done
      fi
      shopt -u nullglob
      echo "total: $COUNT agent(s) for $SRC_ROOT ($SRC_DIR)"
      exit 0
    fi

    if [ -z "$SPEC" ]; then usage; fi

    # SPEC may be an explicit agent root (an existing dir with a meta file),
    # or an agent id resolved by source path (--from) or uniquely under
    # $OPENCODE_AGENTS_ROOT.
    if [ -d "$SPEC" ] && [ -f "$SPEC/meta" ]; then
      AGENT_ROOT=$(cd "$SPEC" && pwd -P)
    else
      case "$SPEC" in
        *[!A-Za-z0-9._-]* | "" | "." | "..") echo "opencode-land: bad agent-id: $SPEC" >&2; exit 2 ;;
      esac
      SRC_HINT=""
      if [ -n "$FROM" ]; then
        if [ ! -d "$FROM" ]; then echo "opencode-land: --from is not a directory: $FROM" >&2; exit 1; fi
        SRC_HINT=$(cd "$FROM" && pwd -P)
      else
        # Prefer an agent for the current directory's source repo, so running
        # from the project disambiguates ids that also exist in other projects.
        CWD=$(pwd -P)
        if CWD_ROOT=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null); then
          if [ -d "$AGENTS_ROOT/''${CWD_ROOT##*/}__$(printf %s "$CWD_ROOT" | sha256sum | cut -c1-8)/$SPEC" ]; then
            SRC_HINT=$CWD
          fi
        elif [ -d "$AGENTS_ROOT/''${CWD##*/}__$(printf %s "$CWD" | sha256sum | cut -c1-8)/$SPEC" ]; then
          SRC_HINT=$CWD
        fi
      fi
      if [ -n "$SRC_HINT" ]; then
        if SRC_ROOT=$(git -C "$SRC_HINT" rev-parse --show-toplevel 2>/dev/null); then :; else SRC_ROOT=$SRC_HINT; fi
        PROJECT=$(basename "$SRC_ROOT")
        SRC_HASH=$(printf %s "$SRC_ROOT" | sha256sum | cut -c1-8)
        AGENT_ROOT="$AGENTS_ROOT/''${PROJECT}__''${SRC_HASH}/$SPEC"
        if [ ! -f "$AGENT_ROOT/meta" ]; then
          echo "opencode-land: no agent '$SPEC' for source $SRC_ROOT (expected $AGENT_ROOT)" >&2
          exit 1
        fi
      else
        matches=()
        shopt -s nullglob
        for d in "$AGENTS_ROOT"/*/"$SPEC"; do
          if [ -d "$d" ] && [ -f "$d/meta" ]; then matches+=("$d"); fi
        done
        shopt -u nullglob
        if [ "''${#matches[@]}" -eq 0 ]; then
          echo "opencode-land: no agent '$SPEC' under $AGENTS_ROOT" >&2
          echo "opencode-land: pass --from <source-dir> or the full agent root" >&2
          exit 1
        fi
        if [ "''${#matches[@]}" -gt 1 ]; then
          echo "opencode-land: multiple agents named '$SPEC'; use --from or pass one of:" >&2
          printf '  %s\n' "''${matches[@]}" >&2
          exit 1
        fi
        AGENT_ROOT="''${matches[0]}"
      fi
    fi

    META="$AGENT_ROOT/meta"
    if [ ! -f "$META" ]; then
      echo "opencode-land: no meta file at $META (not an opencode-sbx agent?)" >&2
      exit 1
    fi
    # shellcheck disable=SC1090
    . "$META"
    # Old metas predate the git field; they were all git agents.
    : "''${git:=1}"
    if [ "$git" != 1 ]; then
      echo "opencode-land: $AGENT_ROOT is a non-git copy; landing is manual" >&2
      echo "opencode-land: diff/copy files from $AGENT_ROOT/repo yourself" >&2
      exit 1
    fi
    REPO="$AGENT_ROOT/repo"
    if [ ! -d "$REPO/.git" ]; then
      echo "opencode-land: agent clone missing: $REPO" >&2; exit 1
    fi

    if [ -z "$TARGET" ]; then
      TARGET=$(git -C "$source" symbolic-ref --short -q HEAD || echo main)
    fi
    LAND_BRANCH="land/$agent"
    if git -C "$source" show-ref --verify --quiet "refs/heads/$LAND_BRANCH"; then
      echo "opencode-land: landing branch $LAND_BRANCH already exists; delete it first" >&2
      exit 1
    fi

    SCRATCH="$AGENT_ROOT/scratch/landing"
    git -C "$source" worktree prune
    if [ -d "$SCRATCH" ]; then
      git -C "$source" worktree remove --force "$SCRATCH" 2>/dev/null || rm -rf "$SCRATCH"
    fi
    git -C "$source" worktree add -q --detach "$SCRATCH" "$TARGET"

    # Fetch the agent branch into the scratch worktree (same repo as source).
    git -C "$SCRATCH" fetch -q "$REPO" "$branch"
    if [ "$snapshot" != none ]; then
      RANGE="$snapshot..FETCH_HEAD"
    else
      RANGE="$base..FETCH_HEAD"
    fi

    # cherry-pick takes commits, not ranges: expand first. Signing off:
    # the scratch worktree shares the source repo's config (gpgsign), and
    # landing should not block on gpg; sign the final merge yourself.
    COMMITS=$(git -C "$SCRATCH" rev-list --reverse "$RANGE")
    if [ -n "$COMMITS" ] && ! GIT_CONFIG_COUNT=2 \
      GIT_CONFIG_KEY_0=commit.gpgsign GIT_CONFIG_VALUE_0=false \
      GIT_CONFIG_KEY_1=tag.gpgsign GIT_CONFIG_VALUE_1=false \
      git -C "$SCRATCH" cherry-pick --quiet $COMMITS; then
      git -C "$SCRATCH" cherry-pick --abort 2>/dev/null || true
      echo "opencode-land: cherry-pick conflicted; source tree untouched." >&2
      echo "opencode-land: inspect and resolve in $SCRATCH" >&2
      exit 1
    fi

    if [ "$(git -C "$SCRATCH" rev-parse HEAD)" = "$(git -C "$source" rev-parse "$TARGET")" ]; then
      git -C "$source" worktree remove --force "$SCRATCH"
      echo "opencode-land: agent $agent made no landable commits beyond $RANGE"
      if [ -n "$(git -C "$REPO" status --porcelain)" ]; then
        echo "opencode-land: agent clone has uncommitted changes; ask the agent to commit them (repo: $REPO)"
        echo "opencode-land: inspect: git -C $REPO status"
        exit 1
      fi
      if [ "$PURGE" -eq 1 ]; then
        rm -rf "$AGENT_ROOT"
        echo "opencode-land: agent had no changes; purged $AGENT_ROOT"
      fi
      exit 0
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
      echo "opencode-land: dry run - would land these commits on $TARGET:"
      git -C "$SCRATCH" log --oneline "$TARGET..HEAD"
      git -C "$source" worktree remove --force "$SCRATCH"
      exit 0
    fi

    git -C "$SCRATCH" checkout -q -b "$LAND_BRANCH"
    git -C "$source" worktree remove --force "$SCRATCH"
    echo "opencode-land: landed agent $agent as branch $LAND_BRANCH in $source"
    echo "opencode-land: review: git -C $source log --stat $TARGET..$LAND_BRANCH"
    echo "opencode-land: merge:  git -C $source merge $LAND_BRANCH"
    if [ "$PURGE" -eq 1 ]; then
      rm -rf "$AGENT_ROOT"
      echo "opencode-land: purged agent root $AGENT_ROOT"
    fi
  '';

  # Print the repo path (or agent root with --root) of an opencode-sbx agent.
  # Handy for `codium $(opencode-pwd fix-login)`.
  opencodePwd = pkgs.writeShellScriptBin "opencode-pwd" ''
    set -euo pipefail

    usage() {
      echo "Usage: opencode-pwd [--from <path>] [--root] <agent-id>" >&2
      echo "Prints the agent's repo directory by default (for codium), or its root with --root." >&2
      exit 2
    }

    FROM=""
    ROOT=0
    AGENT_ID=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --from) FROM=$2; shift 2 ;;
        --root) ROOT=1; shift ;;
        -h | --help) usage ;;
        --) shift; if [ $# -gt 0 ]; then AGENT_ID=$1; shift; fi ;;
        -*) echo "opencode-pwd: unknown option: $1" >&2; usage ;;
        *)
          if [ -z "$AGENT_ID" ]; then AGENT_ID=$1; shift
          else echo "opencode-pwd: unexpected argument: $1" >&2; usage
          fi ;;
      esac
    done
    if [ -z "$AGENT_ID" ]; then usage; fi
    case "$AGENT_ID" in
      *[!A-Za-z0-9._-]* | "" | "." | "..") echo "opencode-pwd: bad agent-id: $AGENT_ID" >&2; exit 2 ;;
    esac

    if [ -n "$FROM" ]; then
      if [ ! -d "$FROM" ]; then echo "opencode-pwd: --from is not a directory: $FROM" >&2; exit 1; fi
      SRC=$(cd "$FROM" && pwd -P)
    else
      SRC=$PWD
    fi
    if SRC_ROOT=$(git -C "$SRC" rev-parse --show-toplevel 2>/dev/null); then :; else SRC_ROOT=$SRC; fi
    PROJECT=$(basename "$SRC_ROOT")
    SRC_HASH=$(printf %s "$SRC_ROOT" | sha256sum | cut -c1-8)
    AGENTS_ROOT="''${OPENCODE_AGENTS_ROOT:-$HOME/agents}"
    AGENT_ROOT="$AGENTS_ROOT/''${PROJECT}__''${SRC_HASH}/$AGENT_ID"
    if [ ! -d "$AGENT_ROOT" ]; then
      echo "opencode-pwd: no agent $AGENT_ID for source $SRC_ROOT (expected $AGENT_ROOT)" >&2
      exit 1
    fi
    if [ "$ROOT" -eq 1 ]; then
      printf '%s\n' "$AGENT_ROOT"
    else
      if [ ! -d "$AGENT_ROOT/repo" ]; then
        echo "opencode-pwd: agent repo missing: $AGENT_ROOT/repo" >&2
        exit 1
      fi
      printf '%s\n' "$AGENT_ROOT/repo"
    fi
  '';
in
{
  options.lumpiastyHome.dev = lib.mkEnableOption "Dev account";

  config = lib.mkIf (config.lumpiastyHome.dev && osConfig.lumpiasty.pc) {
    programs.git = {
      enable = true;
      lfs.enable = true;
      settings.user = {
        name = "Lumpiasty";
        email = "arek.dzski@gmail.com";
      };
    };

    programs.vscodium = {
      enable = true;
      profiles.default.extensions = with pkgs.vscode-extensions; [
        mkhl.direnv
        jnoortheen.nix-ide
        hashicorp.hcl
        ms-python.python
        ms-python.vscode-python-envs
        ms-python.debugpy
      ];
      argvSettings = {
        # https://github.com/microsoft/vscode/issues/262065#issue-3328712020
        disable-hardware-acceleration = osConfig.networking.hostName == "acer";
        # If not set, vscode errors out when starting with "argv.json incorrect"
        enable-crash-reporter = false;
      };
    };

    # Just a fixed-location executable that launches claude code
    # so we can point vscode's extenstion at it, not the nix store path
    # remove it once we configure vscode using nix
    home.file.".config/claude-code-wrapper" = {
      text = ''
        #!${pkgs.stdenv.shell}
        exec ${pkgs.claude-code}/bin/claude "$@"
      '';
      executable = true;
    };

    home.packages = with pkgs; [
      nil
      kubectl
      kubectx
      k9s
      kubectl
      kubernetes-helm
      xonsh
      gnumake
      docker
      docker-buildx
      proton-vpn
      devenv
      dig
      whois
      mtr
      codex
      claude-code
      dua
      sshfs
    ] ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [
      # Sandboxed OpenCode (nono Landlock + namespaces); see opencode-sbx.
      nono
      opencodeSbx
      opencodeLand
      opencodePwd
    ] ++ lib.filter (lib.meta.availableOn pkgs.stdenv.hostPlatform) [
      winbox4
    ];

    # Vendored nono profiles for opencode-sbx (Linux only; the macOS Seatbelt
    # variant is future work). The launcher reads them from the host's config
    # dir before switching to per-agent XDG dirs.
    xdg.configFile."nono/profiles/opencode-sbx.json" =
      lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
        source = ./opencode-sandbox/profile.json;
      };
    xdg.configFile."nono/profiles/opencode-sbx-strict.json" =
      lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
        source = ./opencode-sandbox/profile-strict.json;
      };

    # SSH config
    programs.ssh = {
      enable = true;
      # evaluation warning: user profile: `programs.ssh` default values will be removed in the future.
      # Consider setting `programs.ssh.enableDefaultConfig` to false,
      # and manually set the default values you want to keep at
      # `programs.ssh.matchBlocks."*"`.
      enableDefaultConfig = false;

      settings."*" = {
        User = "root";
        ControlMaster = "auto";
        ControlPersist = "3600";
        ControlPath = lib.mkIf config.lumpiastyHome.linux "/run/user/%i/ssh-socket-%r@%h:%p";
        ServerAliveInterval = 20;
      };

      settings."github.com".User = "git";

      extraConfig = ''
        Include config_local
      '';
    };

    programs.direnv.enable = true;

    # Replace the default bash integration with our own
    # which can be disabled with the DISABLE_DIRENV environment variable
    # useful for VSCode's integrated terminal with direnv extension
    # so we don't apply the direnv hook twice
    # TODO: configure vscode to set DISABLE_DIRENV in the integrated terminal
    programs.direnv.enableBashIntegration = false;
    programs.bash.initExtra = (
      # Using `mkAfter` to make it more likely to appear after other
      # manipulations of the prompt.
      lib.mkAfter ''
        if [ -z "$DISABLE_DIRENV" ]; then
          eval "$(${lib.getExe config.programs.direnv.package} hook bash)"
        fi
      ''
    );

    programs.opencode = {
      enable = true;
      settings = {
        mcp.servers = lib.mapAttrs (_: opencodeMcpServer) config.programs.mcp.servers;
        # "worker" is the subagent the subagent-worktree plugin isolates:
        # it gets its own git worktree (branched from the parent's HEAD plus
        # a snapshot of the parent's uncommitted state) on every launch.
        # It inherits the parent's model; questions and nesting are denied
        # so the parent stays the only one talking to you.
        agents.worker = {
          description = "Editing subagent that runs in its own isolated git worktree, branched from the parent's current HEAD including uncommitted changes. Use for parallel code changes that must not collide with the parent's work or other workers. Reports its worktree path and branch; the parent merges the branch afterwards.";
          mode = "subagent";
          permissions = [
            { action = "question"; resource = "*"; effect = "deny"; }
            { action = "subagent"; resource = "*"; effect = "deny"; }
          ];
        };
        # Defense in depth on top of the nono sandbox (opencode-sbx). The
        # sandbox is the real boundary; these keep the unsandboxed host
        # launch from quietly doing the same things.
        permissions = [
          { action = "external_directory"; resource = "*"; effect = "ask"; }
          { action = "read"; resource = "*.env"; effect = "ask"; }
          { action = "read"; resource = "*.env.*"; effect = "ask"; }
          { action = "shell"; resource = "git push *"; effect = "deny"; }
          { action = "shell"; resource = "sudo *"; effect = "deny"; }
        ];
        providers.splash = {
          name = "Splash";
          package = "@opencode/ai/providers/openai-compatible";
          settings.baseURL = "http://100.96.188.75:8000/v1";
          compatibility.reasoningField = "reasoning_content";
          models.glimmer_1_5 = {
            name = "Muse Glimmer 1.5";
            limit.context = 1048576;
            capabilities = {
              tools = true;
              input = [ "text" "image" "pdf" ];
              output = [ "text" ];
              reasoning = {
                supported = true;
                effort = [ "low" "medium" "high" "xhigh" ];
              };
            };
          };
        };
      };
    };

    xdg.configFile."opencode/plugins/codemode-tool-index.ts".source =
      ./opencode/plugins/codemode-tool-index.ts;

    # Subagent worktree isolation: isolatedAgents (default: "worker") get
    # their own git worktree branched from the parent's HEAD plus a snapshot
    # of the parent's uncommitted state. See
    # home-modules/opencode/plugins/subagent-worktree.ts.
    xdg.configFile."opencode/plugins/subagent-worktree.ts".source =
      ./opencode/plugins/subagent-worktree.ts;

    programs.mcp.enable = true;
    programs.mcp.servers = {
      github.url = "https://api.githubcopilot.com/mcp/";
      deepwiki.url = "https://mcp.deepwiki.com/mcp";
      kaneo.url = "https://kaneo.lumpiasty.xyz/api/mcp";
      nixos.command = lib.getExe pkgs.mcp-nixos;
    };
  };
}
