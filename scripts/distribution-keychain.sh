#!/bin/bash
# Prints the Developer ID identity to sign with. Used by `make release`.
#
#   scripts/distribution-keychain.sh identity   # print "Developer ID Application: …"
#   scripts/distribution-keychain.sh unlock     # only unlock DIST_KEYCHAIN
#
# With no DIST_KEYCHAIN set, it searches your normal keychain search list (the usual setup).
# With DIST_KEYCHAIN set, it uses that keychain by path, unlocking it first with the password in the
# file named by DIST_PW, if given. That suits a signing keychain kept out of the search list.
# The password is passed to `security -i` on stdin, never as an argument, so it never shows in `ps`.
set -euo pipefail

KEYCHAIN="${DIST_KEYCHAIN:-}"
PWFILE="${DIST_PW:-}"

die() { printf '\033[31m%s\033[0m\n' "$1" >&2; exit 1; }

if [ -n "$KEYCHAIN" ]; then
  [ -f "$KEYCHAIN" ] || die "No keychain at $KEYCHAIN (DIST_KEYCHAIN)."
  case "$KEYCHAIN" in *[[:space:]]*) die "The keychain path must not contain spaces." ;; esac
  if [ -n "$PWFILE" ]; then
    [ -f "$PWFILE" ] || die "No keychain password file at $PWFILE (DIST_PW)."
    out="$(printf 'unlock-keychain -p %s %s\n' "$(cat "$PWFILE")" "$KEYCHAIN" | security -i 2>&1 | grep -v -- ' -p ' || true)"
    if printf '%s' "$out" | grep -q -i -E 'not correct|returned|error'; then
      die "The saved password does not unlock $KEYCHAIN."
    fi
  fi
fi

case "${1:-identity}" in
  unlock) ;;
  identity)
    id="$(security find-identity -v -p codesigning ${KEYCHAIN:+"$KEYCHAIN"} \
          | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
    [ -n "$id" ] || die "No 'Developer ID Application' signing identity found${KEYCHAIN:+ in $KEYCHAIN}. Join the Apple Developer Program and create one in Xcode › Settings › Accounts."
    printf '%s\n' "$id" ;;
  *) die "Usage: $0 [identity|unlock]" ;;
esac
