#!/usr/bin/env bash
#
# The CI pipeline of Baldr, run with Ystre CI, the `deps/yci` submodule (https://ystre.github.io/yci).
# By default in place, on the working tree; the debug build is `build/debug`, with coverage and asan.
#
#   ci/pipeline.sh                          everything but tagging
#   ci/pipeline.sh --clean                  on a fresh clone of HEAD in /tmp/workspace/baldr
#   ci/pipeline.sh --clean --with tag-release   a release: everything, then the tag (in this repository)
#   ci/pipeline.sh --changed                only what the changes since master affect
#   ci/pipeline.sh --only function-test     a group of stages (and what they need)
#   ci/pipeline.sh --list                   the stages, and what would run
#   ci/pipeline.sh --help                   all options
#
# Build variants, by environment variable:
#
#   BALDR_COVERAGE=0          the debug build without coverage; the coverage stage is skipped
#   BALDR_CONAN_PROFILE=      Conan's default host profile instead of env/conan-profile (another
#                             compiler or platform, e.g. macOS)

ROOT="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
# shellcheck source=../deps/yci/lib/yci.sh
source "${ROOT}/deps/yci/lib/yci.sh" || { echo "run: git submodule update --init" >&2; exit 2; }

BALDR_COVERAGE="${BALDR_COVERAGE:-1}"
BALDR_CONAN_PROFILE="${BALDR_CONAN_PROFILE-env/conan-profile}"

DEBUG_DIR=build/debug
RELEASE_DIR=build/release
PACKAGE_DIR=build/package

CPP_PATHS='CMakeLists.txt *.cmake cmake/ conanfile.txt env/ deps/ libutl/ baldr/ res/'
TEST_PATHS='tests/CMakeLists.txt tests/*.cpp tests/*.txt tests/*.Dockerfile tests/cmake-project/ tests/make-project/'
PACKAGE_PATHS='tools/debug-info.sh tools/install-script.sh'

# The CMake options shared by the debug and the release build
cmake_common() {
    printf '%s\n' "-DCMAKE_PROJECT_TOP_LEVEL_INCLUDES=${PWD}/env/conan_provider.cmake"
    [[ -z "${BALDR_CONAN_PROFILE}" ]] || printf '%s\n' "-DCONAN_HOST_PROFILE=${PWD}/${BALDR_CONAN_PROFILE}"
}

# The same shellcheck everywhere, the version in env/shellcheck-version: the CI runner installs that
# release, and another version fails here, as its checks differ
lint_shell() {
    command -v shellcheck >/dev/null || yci::skip "shellcheck not installed"
    local expected actual

    expected="$(cat env/shellcheck-version)"
    actual="$(shellcheck --version | awk '/^version:/ { print $2 }')"

    if [[ "${actual}" != "${expected}" ]]; then
        echo "shellcheck ${actual}, but env/shellcheck-version says ${expected}: install that one, or update the file" >&2
        return 1
    fi

    shellcheck ci/*.sh tools/*.sh tests/*.sh

    yci::note "shellcheck ${actual}"
}

build() {
    local options
    read -r -d '' -a options < <(cmake_common) || true

    yci::step conan-export \
        conan export deps/nova-cpp/libnova

    yci::step configure \
        cmake -S . \
            -B "${DEBUG_DIR}" \
            -DCMAKE_BUILD_TYPE=Debug \
            -DSANITIZERS=asan \
            "-DCOVERAGE=${BALDR_COVERAGE}" \
            "${options[@]}"

    yci::step compile \
        cmake --build "${DEBUG_DIR}"

    yci::note "coverage ${BALDR_COVERAGE}, profile ${BALDR_CONAN_PROFILE:-default}"
}

unit_test() {
    local out="${YCI_STAGE_DIR}/ctest.txt"
    ctest --test-dir "${DEBUG_DIR}" --build-config Debug --output-on-failure | tee "${out}"
    yci::note "$(grep -Eo '[0-9]+% tests passed.*' "${out}")"
}

classifier_test() {
    "${DEBUG_DIR}/tests/classifier-check" res/classifier.toml tests/classifier-lines.txt
}

coverage() {
    (( BALDR_COVERAGE )) || yci::skip "BALDR_COVERAGE=0"

    local out="${YCI_ARTIFACTS}/coverage"
    local filters=(--root . --exclude '.*test.*' --exclude '.*_deps.*')

    mkdir -p "${out}"
    yci::step cobertura \
        gcovr "${DEBUG_DIR}" \
            "${filters[@]}" \
            --cobertura \
            --output "${out}/cobertura.xml"

    yci::step html \
        gcovr "${DEBUG_DIR}" \
            "${filters[@]}" \
            --html-details \
            --output "${out}/baldr.html" \
            --print-summary

    yci::note "$(grep -Eo 'lines: [0-9.]+%' "${YCI_STAGE_LOG}" | tail -n1)"
}

build_release() {
    local options
    read -r -d '' -a options < <(cmake_common) || true

    yci::step configure \
        cmake -S . \
            -B "${RELEASE_DIR}" \
            -DCMAKE_BUILD_TYPE=Release \
            -DBALDR_STATIC_LINK=ON \
            "${options[@]}"

    yci::step compile \
        cmake --build "${RELEASE_DIR}"
}

# Moves a split debug file to `<debug dir>/lib/debug/.build-id/<xx>/<rest>.debug`, the layout gdb looks up
stamp_build_id() {
    local file="$1"
    local debug_dir="$2"
    local build_id

    build_id=$(readelf -n "${file}" | awk '/Build ID/ { print $3 }')
    mkdir -p "${debug_dir}/lib/debug/.build-id/${build_id:0:2}"
    mv "${file}" "${debug_dir}/lib/debug/.build-id/${build_id:0:2}/${build_id:2}.debug"
}

# The installer (makeself) and the split debug info, from the release build. The installer unpacks
# `install/` and `install-script.sh`, staged in `archive/`.
package() {
    local archive="${PACKAGE_DIR}/archive"
    local install="${archive}/install"
    local debug_dir="${YCI_STAGE_DIR}/debug-info"

    rm -rf "${PACKAGE_DIR}" "${debug_dir}"
    mkdir -p "${install}" "${debug_dir}"

    yci::step install \
        cmake \
            --install "${RELEASE_DIR}" \
            --prefix "${install}" \
            --component baldr

    yci::step debug-info \
        tools/debug-info.sh "${install}"

    local file
    while IFS= read -r -d '' file; do
        stamp_build_id "${file}" "${debug_dir}"

    done < <(find "${install}" -type f -name '*.debug' -print0)

    yci::step debug-tgz \
        tar -czf "${PACKAGE_DIR}/debug.tgz" \
            -C "${debug_dir}" \
            lib/debug

    cp tools/install-script.sh "${archive}"

    # --nox11: the installer never opens a terminal of its own when it has none (as in a pipeline)
    yci::step makeself \
        makeself --nox11 "${archive}" \
            "${PACKAGE_DIR}/baldr-installer" \
            "Baldr" \
            "./install-script.sh"

    cp "${PACKAGE_DIR}/baldr-installer" "${PACKAGE_DIR}/debug.tgz" "${YCI_ARTIFACTS}/"

    yci::note "installer $(du -h "${PACKAGE_DIR}/baldr-installer" | cut -f1)," \
              "$(tar --list -f "${PACKAGE_DIR}/debug.tgz" | grep -c '\.debug$') debug file(s)"
}

package_test() {
    local target=build/package-test

    rm -rf "${target}"
    INSTALL_PATH="${PWD}/${target}" "${PACKAGE_DIR}/baldr-installer"
    find "${target}" -type f
    test -f "${target}/share/baldr/classifier.toml"
}

# An overview of the artifacts of the run: the files with their sizes, and what the debug info holds.
# Written to the log, to `summary.txt` among the artifacts, and to the job summary on GitHub.
summary() {
    local out="${YCI_ARTIFACTS}/summary.txt"
    local draft="${YCI_STAGE_DIR}/summary.txt"

    {
        echo "Artifacts"
        if command -v tree >/dev/null; then
            tree -h --noreport -L 1 "${YCI_ARTIFACTS}" | tail -n +2
        else
            (cd "${YCI_ARTIFACTS}" && find . -mindepth 1 -maxdepth 1 | sort)
        fi

        [[ ! -d "${YCI_ARTIFACTS}/coverage" ]] \
            || echo "coverage: $(find "${YCI_ARTIFACTS}/coverage" -type f | grep -c .) file(s)"

        if [[ -f "${YCI_ARTIFACTS}/debug.tgz" ]]; then
            echo
            echo "Debug info (debug.tgz)"
            tar --list -f "${YCI_ARTIFACTS}/debug.tgz"
        fi
    } > "${draft}"

    cp "${draft}" "${out}"
    cat "${out}"

    if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
        local fence='```'
        printf '### Artifacts\n\n%s\n%s\n%s\n' "${fence}" "$(cat "${out}")" "${fence}" >> "${GITHUB_STEP_SUMMARY}"
    fi

    yci::note "$(find "${YCI_ARTIFACTS}" -mindepth 1 -maxdepth 1 ! -name summary.txt | grep -c .) artifact(s)," \
              "$(du -sh "${YCI_ARTIFACTS}" | cut -f1)"
}

# A clean run clones this repository, so `origin` of the clone is this repository and its `master`
# is HEAD here: the base comes from the remote of the repository the pipeline started from instead
version_bump() {
    if [[ -z "${CI_BASE_REF:-}" && "${YCI_SOURCE}" != "${PWD}" ]]; then
        CI_BASE_REF="$(git -C "${YCI_SOURCE}" rev-parse --verify --quiet "origin/${GITHUB_BASE_REF:-master}")" || true
    fi
    CI_BASE_REF="${CI_BASE_REF:-}" tools/check-version-bump.sh
}

# Tags the commit in the repository the pipeline started from, so that a clean run tags it too
tag_release() {
    WORKSPACE="${YCI_SOURCE}" tools/tag-release.sh "$(git rev-parse HEAD)"
}

yci::init baldr

yci::stage version-bump                                                        -- version_bump
yci::stage lint-shell      --paths 'ci/ tools/ tests/*.sh env/shellcheck-version' -- lint_shell
yci::stage build           --paths "${CPP_PATHS} tests/"                       -- build
yci::stage unit-test       --paths "${CPP_PATHS} tests/"        --needs build  -- unit_test
yci::stage classifier-test --paths "${CPP_PATHS} ${TEST_PATHS}" --needs build  -- classifier_test

yci::stages function-test \
    --paths "${CPP_PATHS} ${TEST_PATHS}" \
    --needs build \
    -- \
        tests/smoke.sh \
        tests/config.sh \
        tests/static-link.sh \
        tests/glibc.sh

yci::stage coverage \
    --paths "${CPP_PATHS} tests/" \
    --needs 'unit-test classifier-test function-test' \
    -- coverage

yci::stage build-release   --paths "${CPP_PATHS}"                                        -- build_release
yci::stage package         --paths "${CPP_PATHS} ${PACKAGE_PATHS}" --needs build-release -- package
yci::stage package-test    --paths "${CPP_PATHS} ${PACKAGE_PATHS}" --needs package       -- package_test

yci::stage summary         --paths "${CPP_PATHS} ${PACKAGE_PATHS}" --needs package       -- summary

yci::stage tag-release \
    --manual \
    --needs 'version-bump unit-test function-test package-test' \
    -- tag_release

yci::main "$@"
