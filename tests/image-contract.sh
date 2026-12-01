#!/usr/bin/env bash
# Image contract: all three shipped images must be headless and unprivileged.
#
# A production image must contain nothing that lets an attacker who reaches
# code execution pivot: no shell, no perl, no busybox, no package manager. The
# images ship rsync (the single run its entrypoint and the directory of the
# daemon configuration, the inotify variant also inotifywait and its
# entrypoint, the cron variant the cron program and its schedule), their
# libraries, and two empty mount points — nothing else.
#
# The interpreter checks run the interpreter as the container entrypoint
# instead of asking the image to look at its own filesystem: a headless image
# has no `ls` either, so a missing tool must be detected from outside. What is
# in the image is read by exporting it. `--pull=never` keeps docker from
# silently pulling a stale image from the registry when the local build is
# missing; that would test the wrong artefact.
#
# Usage: tests/image-contract.sh [RSYNC INOTIFY CRON]
# The images default to the published names; `npm run test:image` passes the
# images that tests/images.sh built under the tags of this checkout.

set -uo pipefail

RSYNC_IMAGE="${1:-mwaeckerlin/rsync}"
INOTIFY_IMAGE="${2:-mwaeckerlin/rsync:inotify}"
CRON_IMAGE="${3:-mwaeckerlin/rsync:cron}"

PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

# Absence of the interpreter is the pass condition, so the image itself must be
# present — otherwise every check would "pass" on a nonexistent image.
_image_exists() {
    local image="$1"
    if docker image inspect "${image}" > /dev/null 2>&1; then
        return 0
    fi
    _fail "${image}_image_exists" "image not built — run 'npm run build' first"
    return 1
}

_no_interpreter() {
    local image="$1" path="$2" name="$3" status
    shift 3
    docker run --rm --pull=never --entrypoint "${path}" "${image}" "$@" > /dev/null 2>&1
    status=$?
    # docker reports 127 when the program is not found; 126 can be a file that
    # exists but cannot be run, and 125 is a failure of docker itself, so only
    # 127 shows that the program is absent
    case "${status}" in
    0) _fail "${image}_no_${name}" "${path} exists — image is not headless" ;;
    127) _pass "${image}_no_${name}" ;;
    *) _fail "${image}_no_${name}" "docker run ended with status ${status}, so the absence of ${path} was not shown" ;;
    esac
}

# a program in the image starts: its libraries are all there, and it ends with
# exit status 0, unless START_STATUS=any is set for a program whose help text
# ends with another status
_starts() {
    local image="$1" path="$2" name="$3" expected="$4" output status
    shift 4
    output=$(docker run --rm --pull=never --entrypoint "${path}" "${image}" "$@" 2>&1)
    status=$?
    if [[ "${output}" == *"${expected}"* && "${output}" != *"Error loading shared library"* \
          && ( ${status} -eq 0 || "${START_STATUS:-}" == any ) ]]; then
        _pass "${image}_${name}"
    else
        _fail "${image}_${name}" "${path} does not start, exit ${status}: ${output}"
    fi
}

# Only a container that this script created is read and removed, by its id: a
# container of another name or owner is none of ours. `docker create` prints
# the id of the container; anything else is a failure.
CONTAINER_ID=""
_created_id() {
    if [[ "$1" =~ ^[0-9a-f]{64}$ ]]; then
        CONTAINER_ID="$1"
    else
        CONTAINER_ID=""
    fi
    [[ -n "${CONTAINER_ID}" ]]
}

# a container that cannot be removed fails the case: it would stay behind
_remove_container() {
    local id="$1" name="$2" output
    if ! output=$(docker rm "${id}" 2>&1); then
        _fail "${name}_container_removed" "container ${id} could not be removed: ${output}"
    fi
}

# the files of the image as `tar -tv` lists them, left in CONTENTS
_contents() {
    local image="$1" output id
    CONTENTS=""
    if ! output=$(docker create "${image}" 2>&1) || ! _created_id "${output}"; then
        _fail "${image}_container_created" "docker create failed: ${output}"
        return 1
    fi
    id="${CONTAINER_ID}"
    if ! CONTENTS=$(docker export "${id}" | tar -tv --numeric-owner); then
        CONTENTS=""
        _fail "${image}_export" "the files of the image could not be listed"
    fi
    _remove_container "${id}" "${image}_contents"
}

# uid/gid of the image's run user, read from the image's own /etc/passwd, left in RUN_USER
_run_user() {
    local image="$1" output id
    RUN_USER=""
    if ! output=$(docker create "${image}" 2>&1) || ! _created_id "${output}"; then
        _fail "${image}_container_created" "docker create failed: ${output}"
        return 1
    fi
    id="${CONTAINER_ID}"
    if ! RUN_USER=$(docker cp "${id}:/etc/passwd" - | tar -xO | awk -F: '$1 == "somebody" {print $3 "/" $4}'); then
        RUN_USER=""
        _fail "${image}_passwd" "/etc/passwd of the image could not be read"
    fi
    _remove_container "${id}" "${image}_run_user"
}

# `tar -tv` prints mode, owner/group, size, date, time and name; the name is
# matched as the last field, so a path is found whatever its owner.
_holds() {
    local image="$1" path="$2" name="$3"
    if echo "${CONTENTS}" | awk '{print $NF}' | grep -qx "${path}"; then
        _pass "${image}_${name}"
    else
        _fail "${image}_${name}" "${path} is not in the image"
    fi
}

_holds_not() {
    local image="$1" path="$2" name="$3"
    if echo "${CONTENTS}" | awk '{print $NF}' | grep -qx "${path}"; then
        _fail "${image}_${name}" "${path} is in the image"
    else
        _pass "${image}_${name}"
    fi
}

_owned_by_user() {
    local image="$1" path="$2" name="$3" owner
    owner=$(echo "${CONTENTS}" | awk -v p="${path}" '$NF == p {print $2}')
    if [[ -n "${RUN_USER}" && "${owner}" == "${RUN_USER}" ]]; then
        _pass "${image}_${name}"
    else
        _fail "${image}_${name}" "${path} belongs to '${owner}' instead of somebody (${RUN_USER})"
    fi
}

# a directory carries exactly this mode, as `tar -tv` prints it
_mode() {
    local image="$1" path="$2" expected="$3" name="$4" mode
    mode=$(echo "${CONTENTS}" | awk -v p="${path}" '$NF == p {print $1}')
    if [[ "${mode}" == "${expected}" ]]; then
        _pass "${image}_${name}"
    else
        _fail "${image}_${name}" "${path} has mode '${mode}' instead of ${expected}"
    fi
}

_inspect() {
    local image="$1" format="$2" expected="$3" name="$4" actual
    actual=$(docker inspect --format "${format}" "${image}")
    if [[ "${actual}" == "${expected}" ]]; then
        _pass "${image}_${name}"
    else
        _fail "${image}_${name}" "${actual} instead of ${expected}"
    fi
}

# an environment variable of the image carries exactly this value
_env() {
    local image="$1" expected="$2" name="$3"
    if docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "${image}" | grep -qxF "${expected}"; then
        _pass "${image}_${name}"
    else
        _fail "${image}_${name}" "the image has no ${expected}"
    fi
}

echo "==> Image contract: headless images"

for image in "${RSYNC_IMAGE}" "${INOTIFY_IMAGE}" "${CRON_IMAGE}"; do
    _image_exists "${image}" || continue
    _no_interpreter "${image}" /bin/sh       sh      -c :
    _no_interpreter "${image}" /bin/bash     bash    -c :
    _no_interpreter "${image}" /bin/busybox  busybox ls /
    _no_interpreter "${image}" /usr/bin/perl perl    -e 1

    _contents "${image}"
    _run_user "${image}"
    _holds         "${image}" usr/bin/rsync  holds_rsync
    _starts        "${image}" /usr/bin/rsync starts_rsync "rsync  version" --version
    _holds_not     "${image}" sbin/apk       no_package_manager
    _owned_by_user "${image}" source/        source_writable
    _owned_by_user "${image}" target/        target_writable

    _inspect "${image}" '{{.Config.User}}' somebody unprivileged_user
done

image="${RSYNC_IMAGE}"
if _image_exists "${image}"; then
    _contents "${image}"
    _holds   "${image}" usr/bin/init holds_init
    _inspect "${image}" '{{json .Config.Entrypoint}}' '["/usr/bin/init"]' init_entrypoint
    _env     "${image}" "RSYNC_OPTIONS=-avP --delete" default_options
    _env     "${image}" "RSYNCD_MODULES=" default_modules
    _env     "${image}" "RSYNCD_AUTH_USERS=" default_auth_users
    _env     "${image}" "RSYNCD_SECRETS_FILE=" default_secrets_file
    _env     "${image}" "RSYNCD_HOSTS_ALLOW=" default_hosts_allow
    _mode    "${image}" run/rsyncd/ drwxrwxrwt daemon_directory_writable
fi

image="${INOTIFY_IMAGE}"
if _image_exists "${image}"; then
    _contents "${image}"
    _holds   "${image}" usr/bin/inotifywait holds_inotifywait
    START_STATUS=any _starts "${image}" /usr/bin/inotifywait starts_inotifywait "inotifywait" --help
    _holds   "${image}" usr/bin/rsync-watch holds_entrypoint
    _inspect "${image}" '{{json .Config.Entrypoint}}' '["/usr/bin/rsync-watch"]' entrypoint
fi

image="${CRON_IMAGE}"
if _image_exists "${image}"; then
    _contents "${image}"
    _holds   "${image}" usr/bin/cron      holds_cron
    _holds   "${image}" etc/cron.d/rsync  holds_schedule
    _inspect "${image}" '{{json .Config.Entrypoint}}' '["/usr/bin/cron"]' cron_entrypoint
    _env "${image}" "RSYNC_SCHEDULE=0 * * * *"    default_schedule
    _env "${image}" "RSYNC_OPTIONS=-avP --delete" default_cron_options
fi

echo ""
echo "==> Image contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
