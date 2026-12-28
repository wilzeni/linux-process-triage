#!/usr/bin/env bash

set -euo pipefail

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

[[ $# -eq 1 ]] || die 'Usage: scripts/build-release.sh vMAJOR.MINOR.PATCH'
tag=$1
[[ $tag =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
    die 'Expected a stable semantic version tag'

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd -- "$root"

ref="refs/tags/$tag"
tag_type=$(git cat-file -t "$ref" 2>/dev/null) || die "Tag does not exist: $tag"
[[ $tag_type == tag ]] || die 'An annotated release tag is required'
commit=$(git rev-parse --verify "${ref}^{commit}") || die 'Cannot resolve release commit'

dist="$root/dist"
destination="$dist/$tag"
[[ ! -L $dist ]] || die 'The dist directory must not be a symbolic link'
mkdir -p -- "$dist"
[[ ! -e $destination && ! -L $destination ]] || die 'Release output already exists'

stage=$(mktemp -d -- "$dist/.$tag.XXXXXX")
cleanup() {
    if [[ -n $stage && -d $stage ]]; then
        rm -f -- "$stage/process-triage" "$stage/SHA256SUMS"
        rmdir -- "$stage" || true
    fi
}
trap cleanup EXIT

# Use the exact committed blob, never a potentially modified working-tree file.
git cat-file blob "$commit:src/process-triage.sh" > "$stage/process-triage"
chmod 0755 -- "$stage/process-triage"
bash -n "$stage/process-triage"
actual_version=$("$stage/process-triage" --version)
[[ $actual_version == "process-triage ${tag#v}" ]] ||
    die 'Executable version does not match release tag'

(
    cd -- "$stage"
    sha256sum process-triage > SHA256SUMS
    sha256sum --check SHA256SUMS
)

# Do not replace an existing release directory, including on a repeated build.
mv -T -n -- "$stage" "$destination"
[[ ! -e $stage ]] || die 'Release output already exists'
stage=
trap - EXIT

printf 'Release tag: %s\n' "$tag"
printf 'Release commit: %s\n' "$commit"
printf 'Artifacts: %s\n' "$destination"
