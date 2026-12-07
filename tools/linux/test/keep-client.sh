#!/usr/bin/env bash
# Tests that the Linux installer (and the macOS starter) never remove or replace the player's client.
# Plain bash, no Wine: umu-run and wine are stubs, packages and the Proton download are skipped, and
# everything happens in a temporary HOME. Run on its own or through run-tests.sh:
#
#   tools/linux/test/keep-client.sh
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT=$HERE/../bezgelor-linux.sh
MAC_SCRIPT=$HERE/../../macos/wildstar-wine.sh
WORK=$(mktemp -d "${TMPDIR:-/tmp}/bezgelor-keep-client.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
REL='drive_c/Program Files (x86)/NCSOFT/WildStar'

PASSED=0
FAILED=0
ok() { PASSED=$((PASSED + 1)); }
bad() {
  FAILED=$((FAILED + 1))
  printf 'FAIL: %s\n' "$1" >&2
  [[ -z ${2:-} ]] || printf '%s\n' "$2" | sed 's/^/      /' >&2
}
assert_has() { if [[ $3 == *"$2"* ]]; then ok; else bad "$1" "missing: $2
in:
$3"; fi; }
assert_lacks() { if [[ $3 != *"$2"* ]]; then ok; else bad "$1" "unexpected: $2
in:
$3"; fi; }
# assert_client NAME DIR: the client in DIR is still there, with its contents.
assert_client() {
  if [[ -f $2/Client64/WildStar64.exe && $(cat "$2/Client64/WildStar64.exe") == exe-$3 && -f $2/Patch/ClientData.archive ]]; then
    ok
  else
    bad "$1: the client in $2 is gone or changed" "$(ls -la "$2" 2>&1)"
  fi
}

STUBS=$WORK/stubs
mkdir -p "$STUBS"
printf '#!/bin/sh\necho "umu-launcher version 9.9.9 (test)"\n' >"$STUBS/umu-run"
printf '#!/bin/sh\necho "WINE RAN $*"\n' >"$STUBS/wine"
chmod +x "$STUBS"/*

# fake_client DIR TAG: a client folder whose WildStar64.exe holds "exe-TAG".
fake_client() {
  mkdir -p "$1/Client64" "$1/Patch"
  printf 'exe-%s' "$2" >"$1/Client64/WildStar64.exe"
  printf 'data' >"$1/Patch/ClientData.archive"
}
new_home() { mktemp -d "$WORK/home.XXXXXX"; }
# sh_run HOME [VAR=value...] -- args...: the script as a player runs it, in a clean environment.
sh_run() {
  local h=$1
  shift
  local vars=()
  while [[ $1 != -- ]]; do vars+=("$1"); shift; done
  shift
  env -i HOME="$h" PATH="$STUBS:/usr/bin:/bin" TMPDIR="$WORK" NO_COLOR=1 WILDSTAR_SKIP_32BIT_CHECK=1 \
    ${vars[@]+"${vars[@]}"} bash "$SCRIPT" "$@" </dev/null 2>&1
}
install_args=(install --yes --no-packages --no-warmup --server test.example)

# ---- the client is the prefix's install folder itself (Discord report 1577386678748717169) ------------
H=$(new_home)
P=$H/Games/wildstar
C=$P/$REL
fake_client "$C" a
out=$(sh_run "$H" -- "${install_args[@]}" --client-dir "$C" --prefix "$P")
assert_client "install, client at the install path" "$C" a
assert_lacks "install, client at the install path: never offers to remove it" "Remove that copy" "$out"
assert_has "install, client at the install path: says no link is needed" "no link needed" "$out"
if [[ -L $C ]]; then bad "install, client at the install path: replaced by a link"; else ok; fi
out=$(sh_run "$H" -- doctor)
assert_has "doctor, client at the install path: passes" "PASS  Install folder" "$out"
assert_lacks "doctor never suggests rm -rf" "rm -rf" "$out"
out=$(sh_run "$H" -- play --dry-run)
assert_lacks "play, client at the install path: not called a copy" "is a copy of the client" "$out"
assert_has "play, client at the install path: starts" "starter command line" "$out"
assert_client "play, client at the install path" "$C" a

# the same, found from the folder the installer is run in (no --client-dir)
H=$(new_home)
P=$H/Games/wildstar
C=$P/$REL
fake_client "$C" b
out=$(cd "$C" && sh_run "$H" WILDSTAR_PREFIX="$P" -- "${install_args[@]}")
assert_client "install from inside the client folder" "$C" b

# the install folder reaches the client through a linked parent folder
H=$(new_home)
P=$H/prefix
C=$H/Games/NCSOFT/WildStar
fake_client "$C" c
mkdir -p "$P/drive_c/Program Files (x86)"
ln -s "$H/Games/NCSOFT" "$P/drive_c/Program Files (x86)/NCSOFT"
out=$(sh_run "$H" -- "${install_args[@]}" --client-dir "$C" --prefix "$P")
assert_client "install, install folder reached through a link" "$C" c
assert_lacks "install, install folder reached through a link: no removal offered" "Remove that copy" "$out"

# ---- a real copy (made by the retail launcher) is moved aside, never deleted --------------------------
H=$(new_home)
P=$H/prefix
C=$H/Games/WildStar
fake_client "$C" d
fake_client "$P/$REL" copy
out=$(sh_run "$H" -- "${install_args[@]}" --client-dir "$C" --prefix "$P")
assert_client "install, separate copy: the client" "$C" d
backup=$(find "$P/drive_c/Program Files (x86)/NCSOFT" -maxdepth 1 -name 'WildStar.bezgelor-backup-*' | head -n 1)
if [[ -n $backup ]]; then assert_client "install, separate copy: kept as a backup" "$backup" copy; else bad "install, separate copy: no backup folder" "$out"; fi
assert_has "install, separate copy: names the backup" "bezgelor-backup-" "$out"
if [[ -L $P/$REL && $(readlink -f "$P/$REL") == "$(readlink -f "$C")" ]]; then ok; else bad "install, separate copy: no link to the client" "$out"; fi

# a copy that holds the client folder inside it is never moved
H=$(new_home)
P=$H/prefix
C=$P/$REL/Live
fake_client "$C" e
out=$(sh_run "$H" -- "${install_args[@]}" --client-dir "$C" --prefix "$P")
assert_client "install, client inside the install folder" "$C" e
assert_lacks "install, client inside the install folder: nothing moved" "bezgelor-backup-" "$out"
assert_has "install, client inside the install folder: says why" "Problem:" "$out"

# ---- prefixes that must never be used ------------------------------------------------------------------
H=$(new_home)
C=$H/Games/WildStar
fake_client "$C" f
for bad_prefix in "$H" / "$C" "$C/prefix" "$(dirname "$H")"; do
  rc=0
  out=$(sh_run "$H" -- "${install_args[@]}" --client-dir "$C" --prefix "$bad_prefix") || rc=$?
  if [[ $rc -ne 0 ]]; then ok; else bad "install refuses the prefix $bad_prefix" "$out"; fi
  assert_has "install refuses the prefix $bad_prefix: says so" "refusing to use" "$out"
done
assert_client "refused prefixes" "$C" f
if [[ -e $C/drive_c || -e $C/prefix ]]; then bad "a refused prefix still created folders in the client"; else ok; fi

# ---- uninstall removes only a prefix it created and marked, and never one that holds a client -----------
H=$(new_home)
P=$H/Games/wildstar
mkdir -p "$P/drive_c/windows"
C=$P/drive_c/Games/WildStar
fake_client "$C" g
sh_run "$H" -- "${install_args[@]}" --client-dir "$C" --prefix "$P" >/dev/null
out=$(sh_run "$H" -- uninstall --remove-prefix --yes)
assert_client "uninstall --remove-prefix, client inside the prefix" "$C" g
assert_has "uninstall, prefix not created by the installer: kept" "kept the prefix" "$out"

H=$(new_home)
P=$H/prefix
C=$H/Games/WildStar
fake_client "$C" h
sh_run "$H" -- "${install_args[@]}" --client-dir "$C" --prefix "$P" >/dev/null
fake_client "$P/drive_c/Other/WildStar" other
out=$(sh_run "$H" -- uninstall --remove-prefix --yes)
assert_client "uninstall, a marked prefix that holds another client" "$P/drive_c/Other/WildStar" other
assert_has "uninstall, a marked prefix that holds a client: kept" "kept the prefix" "$out"

H=$(new_home)
P=$H/prefix
C=$H/Games/WildStar
fake_client "$C" i
sh_run "$H" -- "${install_args[@]}" --client-dir "$C" --prefix "$P" >/dev/null
mkdir -p "$P/drive_c/windows"
out=$(sh_run "$H" -- uninstall --remove-prefix --yes)
if [[ -e $P ]]; then bad "uninstall removes the prefix the installer created" "$out"; else ok; fi
assert_client "uninstall of a marked prefix linked to the client" "$C" i

# ---- macOS starter: a client at the install path is used, not called a copy to delete ------------------
H=$(new_home)
P=$H/Bottle
C=$P/$REL
fake_client "$C" mac
out=$(env -i HOME="$H" PATH="$STUBS:/usr/bin:/bin" WILDSTAR_WINE="$STUBS/wine" WILDSTAR_PREFIX="$P" \
  WILDSTAR_CLIENT_DIR="$C" bash "$MAC_SCRIPT" test.example 2>&1 </dev/null)
assert_client "macOS, client at the install path" "$C" mac
assert_lacks "macOS, client at the install path: never told to remove it" "remove it" "$out"
assert_has "macOS, client at the install path: starts" "WINE RAN" "$out"

H=$(new_home)
P=$H/Bottle
C=$P/$REL/Live
fake_client "$C" mac2
rc=0
out=$(env -i HOME="$H" PATH="$STUBS:/usr/bin:/bin" WILDSTAR_WINE="$STUBS/wine" WILDSTAR_PREFIX="$P" \
  WILDSTAR_CLIENT_DIR="$C" bash "$MAC_SCRIPT" test.example 2>&1 </dev/null) || rc=$?
assert_client "macOS, client inside the install folder" "$C" mac2
assert_lacks "macOS, client inside the install folder: never told to remove it" "remove it" "$out"

printf 'keep-client: %s passed, %s failed\n' "$PASSED" "$FAILED"
[[ $FAILED -eq 0 ]]
