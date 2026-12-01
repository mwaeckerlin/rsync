#!/usr/bin/env bash
# The images that the image contract checks. They are built from the project
# under tags of this checkout (tests/stack.sh), the same tags that the
# end-to-end stack runs, so no other checkout can replace an image between its
# build and its check. A run holds the lock of the end-to-end stack of this
# checkout from the build to the removal of the images, so it excludes an
# end-to-end run of the checkout and the other way round.
#
# Usage: tests/images.sh run <contract> <name>...   builds the images, runs
#            tests/<contract>.sh with their tags, removes them, and exits with
#            the status of the contract; a failed build or removal fails too
#        tests/images.sh tag <name>                 prints the tag of the image
#            <name>: rsync, inotify or cron
set -euo pipefail

cd "$(dirname "$0")/.."
source tests/stack.sh

_tag() {
    case "$1" in
        rsync) echo "${E2E_IMAGE}" ;;
        inotify) echo "${E2E_IMAGE_INOTIFY}" ;;
        cron) echo "${E2E_IMAGE_CRON}" ;;
        *) echo "usage: tests/images.sh tag rsync|inotify|cron" >&2; return 2 ;;
    esac
}

case "${1:-}" in
    run)
        contract="${2:?usage: tests/images.sh run <contract> <name>...}"
        shift 2
        tags=()
        for name in "$@"; do
            tags+=("$(_tag "${name}")")
        done
        stack_use rsync-tests
        status=0
        docker compose -f tests/docker-compose.yml build --quiet daemon watch cron > /dev/null || status=$?
        if [[ ${status} -eq 0 ]]; then
            bash "${IMAGES_CONTRACT_DIR:-tests}/${contract}.sh" "${tags[@]}" || status=$?
        fi
        if ! stack_images_down; then
            echo "FAIL  the test images of this checkout could not be removed" >&2
            if [[ ${status} -eq 0 ]]; then
                status=1
            fi
        fi
        exit "${status}"
        ;;
    tag)
        _tag "${2:-}"
        ;;
    *)
        echo "usage: tests/images.sh run <contract> <name>... | tag <name>" >&2
        exit 2
        ;;
esac
