# shellcheck shell=bash disable=SC2034  # sourced: the variables are used by the scripts that source it
# Shared by `tools/check-version-bump.sh` and `tools/tag-release.sh`.

# Paths whose changes are "release-relevant", i.e. they can change baldr's
# behavior or how it's built, and so warrant a version bump and count towards
# "is there something new to release?". Git pathspecs: `:(exclude)` takes a
# path out again, e.g. a submodule that is tooling, not part of the build.
RELEASE_RELEVANT_PATHS=(
    'baldr'
    'cmake'
    'deps'
    ':(exclude)deps/yci'
    'libutl'
    'res'
    'CMakeLists.txt'
    'conanfile.txt'
    'dependencies.cmake'
    'settings.cmake'
)

# Version of baldr at the given ref; the only place that knows where the
# version lives (`version.txt`, `VERSION` before the rename).
version_at() {
    local file
    for file in version.txt VERSION; do
        if git -C "${WORKSPACE}" cat-file -e "$1:${file}" 2>/dev/null; then
            git -C "${WORKSPACE}" show "$1:${file}" | tr -d '[:space:]'
            return 0
        fi
    done
    return 1
}
