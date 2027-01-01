# shellcheck shell=sh
# Sourced by Scripts/package.sh and Scripts/upload-ios.sh (POSIX sh). The three flavours' apps sit
# side by side in dist/, so packaging one replaces only that flavour's outputs: emptying dist/ took the
# other flavours' apps, and with them the bundles their running coordinators and LaunchAgents pointed
# at. The symbols of a packaged Mac build or an uploaded iPhone build are kept outside dist/ and
# .build/, which the next build replaces.

# clear_flavour_outputs <dist> <name suffix> <zip suffix>: remove the flavour's app
# ("Agent Workspace<name suffix>.app"), its zips of any version ("Agent-Workspace<zip suffix>-<version>.zip"),
# and its notarization results ("notarize<zip suffix>-<version>.json"); create <dist> if missing.
# A version starts with a digit, so prod's patterns ("Agent-Workspace-[0-9]*") never match Beta's or
# Local's ("Agent-Workspace-Beta-…").
clear_flavour_outputs() {
  mkdir -p "$1"
  rm -rf "$1/Agent Workspace$2.app"
  for output in "$1/Agent-Workspace$3-"[0-9]*.zip "$1/notarize$3-"[0-9]*.json; do
    if [ -e "$output" ]; then rm -f "$output"; fi
  done
}

# binary_uuids <binary or dSYM>: its "<UUID> (<architecture>)" lines, sorted; nothing when it has none.
binary_uuids() { dwarfdump --uuid "$1" | awk '$1 == "UUID:" { print $2, $3 }' | sort; }

# keep_symbols <set> <binary> <dSYM> [<binary> <dSYM>]…: copy a build's dSYMs to
# ${B4APP_SYMBOLS_DIR:-~/.b4app/symbols}/<set>-<UTC time>/, and keep the newest five of <set>. Fails, keeping
# nothing, when a dSYM is missing or its UUIDs are not its binary's. A subshell, so its names and its
# trap stay here; every failure exits by itself, since `set -e` may be off in the caller.
keep_symbols() (
  root="${B4APP_SYMBOLS_DIR:-$HOME/.b4app/symbols}"
  set_name="$1"
  shift
  folder="$root/$set_name-$(date -u +%Y%m%dT%H%M%SZ)"
  if [ -e "$folder" ]; then
    echo "$folder is there already; its symbols are another build's." >&2
    exit 1
  fi
  mkdir -p "$root" || exit 1
  mkdir "$folder.partial" || exit 1
  trap 'rm -rf "$folder.partial"' EXIT
  while [ $# -gt 0 ]; do
    if [ ! -d "$2" ]; then
      echo "No symbols for $1: $2 is missing." >&2
      exit 1
    fi
    # Compared as sets with their architectures: the app is universal, the coordinator and CLI are not.
    uuids=$(binary_uuids "$1")
    if [ -z "$uuids" ] || [ "$uuids" != "$(binary_uuids "$2")" ]; then
      echo "$2 is not the symbols of $1: their UUIDs differ, or there are none." >&2
      exit 1
    fi
    cp -R "$2" "$folder.partial/" || exit 1
    shift 2
  done
  mv "$folder.partial" "$folder" || exit 1
  # The names sort by time, oldest first. The digit keeps "prod" off "prod-ios-…".
  set -- "$root/$set_name"-[0-9]*Z
  while [ $# -gt 5 ]; do
    rm -rf "$1" || echo "Could not remove the old symbols in $1." >&2
    shift
  done
  echo "Symbols: $folder"
)
