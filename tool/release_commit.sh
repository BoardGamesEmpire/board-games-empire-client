#!/usr/bin/env bash
# Says whether a commit does nothing but move the client's version, as the
# `release` job's commits do (#419). Prints `true` or `false`.
#
# Usage:
#   tool/release_commit.sh <commit>
#
# `true` means the commit has one parent and changes only the `version:`
# lines of the root pubspec and the apps' pubspecs, each from one X.Y.Z+N to
# another. No suite reads those, so the suites that passed on the parent
# would pass again. CI uses that to skip them, so anything in doubt is
# `false`.
#
# It reads what changed, never the message or the author: anyone may write
# `chore(release):`.
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: $0 <commit>" >&2
  exit 64 # EX_USAGE
fi

no() {
  echo false
  exit 0
}

read -r -a line <<< "$(git rev-list --parents --max-count=1 "$1")"
[ "${#line[@]}" -eq 2 ] || no
commit=${line[0]}
parent=${line[1]}

# The file with its version replaced, so that two that differ only there
# compare equal.
without_version() {
  git cat-file blob "$1:$2" |
    sed -E 's/^version: [0-9]+\.[0-9]+\.[0-9]+\+[0-9]+$/version: -/'
}

changes=$(git diff-tree -r --raw --no-renames --no-commit-id "$parent" "$commit")
[ -n "$changes" ] || no

# Each line is `:<old mode> <new mode> <old sha> <new sha> <status>\t<path>`.
while IFS=$'\t' read -r meta path; do
  [[ $meta =~ ^:100644\ 100644\ [0-9a-f]+\ [0-9a-f]+\ M$ ]] || no
  [[ $path =~ ^(apps/[a-z_]+/)?pubspec\.yaml$ ]] || no
  before=$(without_version "$parent" "$path" && echo .)
  after=$(without_version "$commit" "$path" && echo .)
  [ "$before" = "$after" ] || no
done <<< "$changes"

echo true
