#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
NVIM=${NVIM:-nvim}
ASCIINEMA=${ASCIINEMA:-asciinema}
EXPECT=${EXPECT:-expect}
CAST_DIR=${CAST_DIR:-"$SCRIPT_DIR/casts"}
PLUGIN_DIR=${PLUGIN_DIR:-"$SCRIPT_DIR/.plugins"}
MODE=record
FORCE=0

usage() {
  cat <<'EOF'
Usage: demo.sh [--check] [--force]

Records one continuous tour of a small Neovim plugin project: browsing,
renaming, creating, deleting with undo, copying folders, and Git.

Options:
  --check   play the tour without recording it and verify the result;
            does not require asciinema
  --force   replace an existing recording

Set CAST_DIR to choose another recording directory, and PLUGIN_DIR to choose
where the demo's plugins are downloaded (default: demo/.plugins).
EOF
}

while (($#)); do
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --check) MODE=check ;;
    --force) FORCE=1 ;;
    *)
      echo "demo: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

if ! command -v "$NVIM" >/dev/null 2>&1; then
  echo "demo: Neovim executable not found: $NVIM" >&2
  exit 1
fi
if [[ "$MODE" == record ]] && ! command -v "$ASCIINEMA" >/dev/null 2>&1; then
  echo "demo: asciinema executable not found: $ASCIINEMA (use --check to validate without recording)" >&2
  exit 1
fi
if ! command -v "$EXPECT" >/dev/null 2>&1; then
  echo "demo: Expect is required to send real keystrokes: $EXPECT" >&2
  exit 1
fi
if ! command -v git >/dev/null 2>&1; then
  echo 'demo: Git is required to create the demo repository' >&2
  exit 1
fi

# shellcheck source=demo/lib.sh
source "$SCRIPT_DIR/lib.sh"

# The project as the tour should leave it.
validate_fixture() {
  local root=$1 path failed=0
  for path in \
    lua/my-plugin/strings.lua \
    tests/config_spec.lua tests/init_spec.lua tests/utils_spec.lua \
    docs/guide/getting-started.md \
    examples/minimal/init.lua examples/advanced/init.lua; do
    [[ -e "$root/$path" ]] || { echo "demo: expected $path to exist" >&2; failed=1; }
  done
  for path in lua/my-plugin/utils.lua tests/config_test.lua scratch.txt notes.txt; do
    [[ ! -e "$root/$path" ]] || { echo "demo: expected $path to be gone" >&2; failed=1; }
  done
  git -C "$root" diff --cached --name-only | grep -qx README.md \
    || { echo 'demo: expected README.md to be staged' >&2; failed=1; }
  git -C "$root" diff --name-only main...HEAD | grep -qx lua/my-plugin/commands.lua \
    || { echo 'demo: expected the add-commands branch to change commands.lua' >&2; failed=1; }
  ((failed == 0))
}

run_tour() (
  local sandbox workspace cast_file command socket
  sandbox=$(mktemp -d "${TMPDIR:-/tmp}/direct-demo.XXXXXX")
  trap 'rm -rf -- "$sandbox"' EXIT
  workspace="$sandbox/my-plugin"
  mkdir -p "$workspace" "$sandbox/data"
  create_fixture "$workspace"

  export XDG_DATA_HOME="$sandbox/data"
  export DIRECT_DEMO_REPO="$REPO_ROOT"
  export DIRECT_DEMO_WORKSPACE="$workspace"
  export DIRECT_DEMO_PLUGINS="$PLUGIN_DIR"

  # The socket lets drive.expect show captions without typing them.
  socket="$sandbox/nvim.sock"
  # Start inside the project, so messages show paths relative to it.
  cd "$workspace"
  printf -v command '%q ' "$NVIM" --listen "$socket" -u "$SCRIPT_DIR/init.lua" -- .
  if [[ "$MODE" == check ]]; then
    # The same tour, typed into a plain terminal instead of asciinema's.
    echo 'Checking the demo tour (this takes as long as a recording)'
    "$EXPECT" -f "$SCRIPT_DIR/drive.expect" \
      "" "" "$command" "$FORCE" "$NVIM" "$socket"
  else
    mkdir -p "$CAST_DIR"
    cast_file="$CAST_DIR/tour.cast"
    if [[ -e "$cast_file" && $FORCE -ne 1 ]]; then
      echo "demo: recording already exists: $cast_file (pass --force to replace it)" >&2
      return 1
    fi
    echo "Recording the demo tour -> $cast_file"
    "$EXPECT" -f "$SCRIPT_DIR/drive.expect" \
      "$ASCIINEMA" "$cast_file" "$command" "$FORCE" "$NVIM" "$socket"
  fi

  validate_fixture "$workspace"
  echo 'Passed: demo tour'
)

# The tour runs from inside the project, so make these paths absolute first.
[[ "$CAST_DIR" == /* ]] || CAST_DIR="$PWD/$CAST_DIR"
[[ "$PLUGIN_DIR" == /* ]] || PLUGIN_DIR="$PWD/$PLUGIN_DIR"

install_plugins
run_tour
