#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  cat <<'EOF'
Usage:
  register_project.sh --path /absolute/project/path [--name NAME] [--command COMMAND]
                      [--port PORT]... [--url URL] [--group NAME] [--dry-run]
  register_project.sh group list
  register_project.sh group create NAME [PROJECT ...] [--dry-run]
  register_project.sh group move NAME PROJECT... [--dry-run]
  register_project.sh group ungroup PROJECT... [--dry-run]
  register_project.sh group rename NAME NEW_NAME [--dry-run]
  register_project.sh group remove NAME [--dry-run]

Use project UUIDs or unique project names. Override discovery with
CLIMANAGER_CLI_PATH (executable) or CLIMANAGER_PACKAGE_PATH (checkout).
EOF
  exit 0
fi

# Keep existing import invocations working and pass group arguments verbatim.
if [[ "${1:-}" != "group" ]]; then
  set -- import "$@"
fi

if [[ -n "${CLIMANAGER_CLI_PATH:-}" ]]; then
  exec "$CLIMANAGER_CLI_PATH" "$@"
fi

is_package() {
  [[ -f "$1/Package.swift" && -d "$1/Sources/CLIManagerCLI" ]]
}

find_package() {
  local candidate root
  for candidate in "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" "$PWD"; do
    while [[ "$candidate" != "/" ]]; do
      if is_package "$candidate"; then printf '%s\n' "$candidate"; return; fi
      candidate="$(dirname "$candidate")"
    done
  done
  for root in "$HOME/Dev" "$HOME/Developer" "$HOME/Projects" "$HOME/src" "$HOME/code"; do
    for candidate in "$root/cli_manager" "$root/CLIManager" "$root/climanager" "$root/cli-manager"; do
      if is_package "$candidate"; then printf '%s\n' "$candidate"; return; fi
    done
  done
}

package_path="${CLIMANAGER_PACKAGE_PATH:-}"
if [[ -z "$package_path" ]]; then
  if command -v climanager >/dev/null; then exec climanager "$@"; fi
  for app in "$HOME/Applications"/{CLIManagerApp,CLIManager}.app /Applications/{CLIManagerApp,CLIManager}.app; do
    cli="$app/Contents/MacOS/CLIManagerCLI"
    if [[ -x "$cli" ]]; then exec "$cli" "$@"; fi
  done
  package_path="$(find_package)"
fi
if [[ -z "$package_path" ]] || ! is_package "$package_path"; then
  echo "Cannot find CLIManager. Set CLIMANAGER_CLI_PATH or CLIMANAGER_PACKAGE_PATH." >&2
  exit 1
fi

exec swift run --package-path "$package_path" CLIManagerCLI "$@"
