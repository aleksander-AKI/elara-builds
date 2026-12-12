#!/usr/bin/env bash
# Publishes what build/llama.sh made for every variant as a release of this repository: the archives,
# their SHA-256 in SHA256SUMS, and in the notes how each was built. A published release never changes:
# Elara checks each archive against the SHA-256 it took when it was given that release.
#
#   build/publish.sh --tag b13209 dist     # with gh signed in, or GH_TOKEN set, as in CI
set -Eeuo pipefail

VARIANTS="cpu sm61 sm75 sm86 sm89 sm120"

die() {
  printf 'publish.sh: %s\n' "$*" >&2
  exit 1
}

TAG=""
DIST=""
while (($#)); do
  case $1 in
    --tag)
      TAG=${2:?--tag needs a llama.cpp release tag, such as b13209}
      shift
      ;;
    -h | --help)
      sed -n '2,7s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"
      exit 0
      ;;
    -*) die "unknown option $1 (see --help)" ;;
    *) DIST=$1 ;;
  esac
  shift
done
[[ $TAG =~ ^b[0-9]+$ ]] || die "--tag takes a llama.cpp release tag such as b13209"
[[ -d $DIST ]] || die "name the folder the builds are in, such as dist"
cd "$DIST"

release=llama-$TAG
archives=()
for variant in $VARIANTS; do
  name=llama-$TAG-linux-x64-$variant
  [[ -f $name.tar.xz && -f $name.txt ]] || die "$name is missing: every variant goes out together, or none"
  archives+=("$name.tar.xz")
done
if gh release view "$release" >/dev/null 2>&1; then
  die "$release is published already, and a published release does not change"
fi

sha256sum -- "${archives[@]}" >SHA256SUMS
commit=$(sed -n '1s/.*, commit \([0-9a-f]*\),.*/\1/p' "llama-$TAG-linux-x64-cpu.txt")
# The notes are Markdown: its backticks mark code.
# shellcheck disable=SC2016
{
  printf 'llama.cpp [%s](https://github.com/ggml-org/llama.cpp/releases/tag/%s), commit %s, built ' "$TAG" "$TAG" "$commit"
  printf 'from its unchanged source by [this run](%s/%s/actions/runs/%s).\n\n' \
    "${GITHUB_SERVER_URL:-https://github.com}" "${GITHUB_REPOSITORY:-}" "${GITHUB_RUN_ID:-}"
  printf '| Archive | For | Size | SHA-256 |\n|---|---|---|---|\n'
  for archive in "${archives[@]}"; do
    about=$(sed -n '2s/^For [a-z0-9]*, //p' "${archive%.tar.xz}.txt")
    printf '| `%s` | %s | %s | `%s` |\n' "$archive" "$about" "$(du -h "$archive" | cut -f 1)" \
      "$(sha256sum "$archive" | cut -d ' ' -f 1)"
  done
  printf '\nCheck a download with `sha256sum -c SHA256SUMS --ignore-missing`.\n'
  for archive in "${archives[@]}"; do
    printf '\n<details><summary>How %s was built</summary>\n\n```\n' "$archive"
    cat "${archive%.tar.xz}.txt"
    printf '```\n</details>\n'
  done
} >notes.md

gh release create "$release" --title "llama.cpp $TAG" --notes-file notes.md "${archives[@]}" SHA256SUMS
printf 'Published %s\n' "$release"
