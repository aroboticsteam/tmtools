#!/bin/sh
# TMTools image integrity check.
#
#   integrity.sh generate <dir> <root>...   record SHA-256 of every file (and the target of every symlink)
#                                           under the given roots into <dir>; run once while building an image
#   integrity.sh verify                     compare the container's files with that record; exit 1 on any
#                                           modified, missing, added or retargeted file
#
# `verify` reads $TMTOOLS_INTEGRITY_DIR (default /opt/tmtools-integrity). Environment:
#   TMTOOLS_INTEGRITY=warn          log the problem and start anyway (default: refuse to start)
#   TMTOOLS_MANIFEST_SHA256=<hex>   also require the record itself to have this digest (the value `generate`
#                                   prints), so a record rewritten together with the code is caught too
#
# POSIX sh plus coreutils/busybox only, so it runs in the Python (Debian) and nginx (Alpine) images alike.
set -eu
export LC_ALL=C

DIR="${TMTOOLS_INTEGRITY_DIR:-/opt/tmtools-integrity}"

list_files() { # $1 = roots file; sorted regular files under every root (a missing root is reported by the caller)
  while IFS= read -r root; do
    find "$root" -type f
  done < "$1" | sort
}

list_links() { # $1 = roots file; "path<TAB>target" for every symlink
  while IFS= read -r root; do
    find "$root" -type l
  done < "$1" | sort | while IFS= read -r link; do
    printf '%s\t%s\n' "$link" "$(readlink "$link")"
  done
}

manifest_digest() { # $1 = directory holding roots, files.sha256, links.tsv
  cat "$1/roots" "$1/files.sha256" "$1/links.tsv" | sha256sum | cut -d' ' -f1
}

cmd_generate() {
  out="$1"; shift
  mkdir -p "$out"
  : > "$out/roots"
  for root in "$@"; do
    [ -e "$root" ] || { echo "integrity: root not found: $root" >&2; exit 2; }
    printf '%s\n' "$root" >> "$out/roots"
  done
  list_files "$out/roots" | tr '\n' '\0' | xargs -0 sha256sum > "$out/files.sha256"
  list_links "$out/roots" > "$out/links.tsv"
  echo "integrity: $(wc -l < "$out/files.sha256" | tr -d ' ') files, $(wc -l < "$out/links.tsv" | tr -d ' ') symlinks, manifest sha256 $(manifest_digest "$out")"
}

cmd_verify() {
  problems="$(mktemp)"
  trap 'rm -f "$problems"' EXIT
  for f in roots files.sha256; do
    [ -s "$DIR/$f" ] || echo "integrity record missing or empty: $DIR/$f" >> "$problems"
  done
  [ -e "$DIR/links.tsv" ] || echo "integrity record missing: $DIR/links.tsv" >> "$problems"

  if [ ! -s "$problems" ]; then
    if [ -n "${TMTOOLS_MANIFEST_SHA256:-}" ]; then
      actual="$(manifest_digest "$DIR")"
      [ "$actual" = "$TMTOOLS_MANIFEST_SHA256" ] || echo "integrity record digest $actual does not match TMTOOLS_MANIFEST_SHA256" >> "$problems"
    fi
    while IFS= read -r root; do
      [ -e "$root" ] || echo "missing root: $root" >> "$problems"
    done < "$DIR/roots"
  fi

  if [ ! -s "$problems" ]; then
    # modified or deleted files
    sha256sum -c "$DIR/files.sha256" 2>&1 | grep -v ': OK$' | sed 's/^/changed: /' >> "$problems" || true
    # files that were not there at build time
    cut -c67- "$DIR/files.sha256" | sort > "$problems.known"
    list_files "$DIR/roots" | comm -13 "$problems.known" - | sed 's/^/added: /' >> "$problems" || true
    rm -f "$problems.known"
    # symlinks added, removed or pointed somewhere else
    list_links "$DIR/roots" | diff "$DIR/links.tsv" - | grep '^[<>]' | sed 's/^/symlink: /' >> "$problems" || true
  fi

  if [ -s "$problems" ]; then
    echo "TMTools integrity check FAILED: the files in this container are not the ones the image was built with." >&2
    head -n 20 "$problems" >&2
    [ "$(wc -l < "$problems")" -le 20 ] || echo "... and $(( $(wc -l < "$problems") - 20 )) more" >&2
    if [ "${TMTOOLS_INTEGRITY:-enforce}" = "warn" ]; then
      echo "TMTOOLS_INTEGRITY=warn: starting anyway." >&2
      return 0
    fi
    echo "Refusing to start. Pull the image again (or set TMTOOLS_INTEGRITY=warn to start anyway)." >&2
    return 1
  fi
  echo "TMTools integrity check passed ($(wc -l < "$DIR/files.sha256" | tr -d ' ') files)."
}

case "${1:-}" in
  generate) shift; [ "$#" -ge 2 ] || { echo "usage: $0 generate <dir> <root>..." >&2; exit 2; }; cmd_generate "$@" ;;
  verify) cmd_verify ;;
  *) echo "usage: $0 generate <dir> <root>... | verify" >&2; exit 2 ;;
esac
