#!/usr/bin/env bash
# End-to-end tests for mwaeckerlin/rsync, mwaeckerlin/rsync:inotify and
# mwaeckerlin/rsync:cron.
#
# Every test writes real files into real volumes and reads what arrived on the
# other side. Waiting is always for a state (a file present, a run ended), with
# a limit so that a defect ends in FAIL instead of a hang.
#
# Usage: bash tests/run-e2e.sh (the run builds the images it tests, under tags of this checkout)

set -uo pipefail

cd "$(dirname "$0")"
# the stack belongs to the checkout (stack.sh)
source ./stack.sh
stack_use rsync-tests
COMPOSE=(docker compose -f docker-compose.yml --profile manual)
LIMIT=60    # seconds; an upper bound for a state to arrive, never a measurement
FOREIGN=4321:4321

PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }
_check() { if eval "$2"; then _pass "$1"; else _fail "$1" "$3"; fi; }

# the stack is removed at the end, also when the run failed; a removal that
# fails fails a successful run
trap stack_exit EXIT

# run a shell command in the helper, as the images' user or as another one
_h() { "${COMPOSE[@]}" exec -T helper sh -c "$1"; }
_h_as() { "${COMPOSE[@]}" exec -T --user "$1" helper sh -c "$2"; }

# wait until a shell condition in the helper holds, at most $2 or LIMIT seconds
_wait() {
    local i
    for ((i = 0; i < ${2:-$LIMIT}; i++)); do
        _h "$1" && return 0
        sleep 1
    done
    return 1
}

_once() { "${COMPOSE[@]}" run --rm -T once "$@"; }

_count() {
    "${COMPOSE[@]}" logs --no-log-prefix "$1" 2>&1 | grep -c "^\*\*\*\* $2"
}

# a watching service is idle when every run it started has ended
_idle() {
    local i started ended
    for ((i = 0; i < LIMIT; i++)); do
        started=$(_count "$1" "Synchronising")
        ended=$(( $(_count "$1" "Synchronisation finished") + $(_count "$1" "Synchronisation failed") ))
        [[ ${started} -gt 0 && ${started} -eq ${ended} ]] && return 0
        sleep 1
    done
    return 1
}

_running() {
    [[ "$(docker inspect --format '{{.State.Running}}' "$("${COMPOSE[@]}" ps -a -q "$1")")" == true ]]
}

echo "==> Starting the test stack"
stack_down || exit 1
# the stack builds the three images under tags of this checkout; the derived
# image of cron-own is built from the cron variant after it
"${COMPOSE[@]}" build daemon watch cron > /dev/null || exit 1

# the uid and gid of the images' run user, from the image's own /etc/passwd
# the container is read and removed by the id that docker create printed
container=$(docker create --label "claude.machine-run=${PACTA_LOCK_HOLDER_MACHINE:-}" --label "rsync.e2e-owner=${E2E_OWNER}" "${E2E_IMAGE}") || exit 1
if [[ ! "${container}" =~ ^[0-9a-f]{64}$ ]]; then
    echo "FAIL  docker create did not print the id of a container: ${container}"
    exit 1
fi
RUN_IDS=$(docker cp "${container}:/etc/passwd" - | tar -xO | awk -F: '$1 == "somebody" {print $3 ":" $4}')
RUN_IDS_STATUS=$?
if ! docker rm "${container}" > /dev/null; then
    echo "FAIL  the container ${container} could not be removed"
    exit 1
fi
IFS=: read -r RUN_UID RUN_GID <<< "${RUN_IDS}"
if [[ ${RUN_IDS_STATUS} -ne 0 || -z "${RUN_UID}" || -z "${RUN_GID}" ]]; then
    echo "FAIL  the uid and gid of the user somebody could not be read from /etc/passwd of ${E2E_IMAGE}"
    exit 1
fi
export RUN_UID RUN_GID

# the images under test create their volumes first, so the helper, which
# mounts the same volumes, finds them with the ownership of the images
_once --version > /dev/null || { echo "mwaeckerlin/rsync does not start"; exit 1; }
if ! CREATED=$("${COMPOSE[@]}" create --build watch watch-dir watch-opts watch-fail daemon daemon-env daemon-auth daemon-denied cron cron-minute cron-own 2>&1); then
    echo "${CREATED}"
    echo "FAIL: the services under test do not build or cannot be created, no test runs"
    exit 1
fi
if ! STARTED=$("${COMPOSE[@]}" up -d helper 2>&1); then
    echo "${STARTED}"
    echo "FAIL: the helper does not start, no test runs"
    exit 1
fi

echo "==> mwaeckerlin/rsync"

_h 'mkdir -p /once/source/dir && echo alpha > /once/source/a.txt && echo beta > /once/source/dir/b.txt'
_once /source/ /target/ > /dev/null 2>&1
rc=$?
_check once_copies_the_tree \
    '[[ $rc -eq 0 ]] && _h "[ \"\$(cat /once/target/a.txt)\" = alpha ] && [ \"\$(cat /once/target/dir/b.txt)\" = beta ]"' \
    "exit code ${rc}, or the files did not arrive with their content"

_h 'rm /once/source/a.txt'
_once /source/ /target/ > /dev/null 2>&1
_check once_deletes_what_the_source_lost '_h "[ ! -e /once/target/a.txt ] && [ -f /once/target/dir/b.txt ]"' \
    "a.txt is still in the target, or b.txt vanished"

_h 'echo gamma > /once/source/c.txt'
_once -n /source/ /target/ > /dev/null 2>&1
_check once_dry_run_changes_nothing '_h "[ ! -e /once/target/c.txt ]"' "-n copied c.txt"

_h 'echo extra > /once/target/extra.txt'
"${COMPOSE[@]}" run --rm -T --entrypoint /usr/bin/rsync once -a /source/ /target/ > /dev/null 2>&1
_check once_own_options_replace_the_defaults '_h "[ -f /once/target/c.txt ] && [ -f /once/target/extra.txt ]"' \
    "without --delete extra.txt must stay and c.txt must arrive"

_h 'echo env > /once/source/env.txt'
"${COMPOSE[@]}" run --rm -T -e "RSYNC_OPTIONS=-a" once /source/ /target/ > /dev/null 2>&1
rc=$?
_check once_options_from_environment \
    '[[ $rc -eq 0 ]] && _h "[ -f /once/target/env.txt ] && [ -f /once/target/extra.txt ]"' \
    "exit code ${rc}, or env.txt did not arrive, or extra.txt was deleted although RSYNC_OPTIONS=-a has no --delete"

# a directory that only a foreign user may read: 700 and 600, owned by 4321
_h 'chmod 777 /once/source /once/target'
_h_as "${FOREIGN}" 'mkdir /once/source/foreign && echo secret > /once/source/foreign/secret && chmod 600 /once/source/foreign/secret && chmod 700 /once/source/foreign'
_once /source/foreign /target/denied/ > /dev/null 2>&1
rc=$?
_check once_foreign_data_is_refused_to_the_default_user '[[ $rc -eq 23 ]]' "exit code ${rc} instead of 23 (partial transfer)"
"${COMPOSE[@]}" run --rm -T --user "${FOREIGN}" once /source/foreign /target/ > /dev/null 2>&1
rc=$?
_check once_runs_as_the_owner_of_the_data \
    '[[ $rc -eq 0 ]] && _h_as "${FOREIGN}" "[ \"\$(cat /once/target/foreign/secret)\" = secret ] && [ \"\$(stat -c %u:%g /once/target/foreign/secret)\" = ${FOREIGN} ]"' \
    "exit code ${rc}, or the file did not arrive owned by ${FOREIGN}"

_h 'printf "log file = /dev/stdout\n[data]\npath = /target\nread only = no\nuse chroot = no\n" > /daemon/conf/rsyncd.conf'
"${COMPOSE[@]}" start daemon > /dev/null 2>&1
# push /source/dir/ to the module $1, again until the daemon has started
_push() {
    local i
    for ((i = 0; i < LIMIT; i++)); do
        _once /source/dir/ "$1" > /dev/null 2>&1 && return 0
        sleep 1
    done
    return 1
}
_check daemon_receives_a_push '_push rsync://daemon:8873/data/ && _h "[ \"\$(cat /daemon/data/b.txt)\" = beta ]"' \
    "the daemon did not accept the push, or b.txt did not arrive"

_h 'echo served > /denv/source/served.txt'
"${COMPOSE[@]}" start daemon-env > /dev/null 2>&1
_check daemon_modules_from_environment '_push rsync://daemon-env:8873/data/ && _h "[ \"\$(cat /denv/data/b.txt)\" = beta ]"' \
    "the writable module data of RSYNCD_MODULES did not accept the push, or b.txt did not arrive"

_once /source/dir/ rsync://daemon-env:8873/files/ > /dev/null 2>&1
rc=$?
_check daemon_read_only_module_refuses_a_push \
    '[[ $rc -ne 0 ]] && _h "[ ! -e /denv/source/b.txt ] && [ -f /denv/source/served.txt ]"' \
    "exit code ${rc}: the read-only module files accepted the push, or lost served.txt"

_once rsync://daemon-env:8873/files/ /target/pulled/ > /dev/null 2>&1
rc=$?
_check daemon_read_only_module_serves_its_files \
    '[[ $rc -eq 0 ]] && _h "[ \"\$(cat /once/target/pulled/served.txt)\" = served ]"' \
    "exit code ${rc}, or served.txt of the read-only module files did not arrive"

out=$("${COMPOSE[@]}" logs --no-log-prefix daemon-env 2>&1)
_check daemon_configuration_is_logged \
    '[[ "${out}" == *"[data]"*"path = /target"*"read only = no"*"[files]"*"path = /source"*"read only = yes"* ]]' \
    "the log does not show the configuration of RSYNCD_MODULES: ${out}"

# every value is refused before the daemon starts; the limit ends a daemon
# that started although it should not have
_modules_refused() {
    local value out rc
    for value in "$@"; do
        out=$(timeout "${LIMIT}" "${COMPOSE[@]}" run --rm -T -e "RSYNCD_MODULES=${value}" daemon-env 2>&1)
        rc=$?
        if [[ $rc -eq 0 || $rc -eq 124 || "${out}" != *"invalid RSYNCD_MODULES entry"* ]]; then
            echo "    ${value@Q}: exit code ${rc}: ${out}"
            return 1
        fi
    done
}
_modules_refused $'data=/target\nuid = 0' $'data=/target\n[evil]' 'data=target' 'data=/target;x' \
    'data=/target:rx' 'da ta=/target' 'global=/target' 'data=/target data=/source'
rc=$?
_check daemon_invalid_modules_are_refused '[[ $rc -eq 0 ]]' "a value of RSYNCD_MODULES was not refused"

# a secrets file readable by everybody, as a docker secret arrives
_h 'printf "alice:alice-secret\n" > /dauth/conf/rsyncd.secrets && chmod 644 /dauth/conf/rsyncd.secrets'
"${COMPOSE[@]}" start daemon-auth > /dev/null 2>&1
# push /source/dir/ to $2 with the password $1, again until the daemon has started
_push_as() {
    local i
    for ((i = 0; i < LIMIT; i++)); do
        "${COMPOSE[@]}" run --rm -T -e "RSYNC_PASSWORD=$1" once /source/dir/ "$2" > /dev/null 2>&1 && return 0
        sleep 1
    done
    return 1
}
_check daemon_auth_accepts_the_password \
    '_push_as alice-secret rsync://alice@daemon-auth:8873/data/ && _h "[ \"\$(cat /dauth/data/b.txt)\" = beta ]"' \
    "the daemon with RSYNCD_AUTH_USERS, RSYNCD_SECRETS_FILE and RSYNCD_HOSTS_ALLOW did not accept alice, or b.txt did not arrive"

out=$(timeout "${LIMIT}" "${COMPOSE[@]}" run --rm -T -e RSYNC_PASSWORD=wrong once /source/dir/ rsync://alice@daemon-auth:8873/data/wrong/ 2>&1)
rc=$?
_check daemon_auth_refuses_a_wrong_password \
    '[[ $rc -ne 0 && $rc -ne 124 && "${out}" == *"auth failed"* ]] && _h "[ ! -e /dauth/data/wrong ]"' \
    "exit code ${rc}: ${out}"

out=$(timeout "${LIMIT}" "${COMPOSE[@]}" run --rm -T -e RSYNC_PASSWORD=alice-secret once /source/dir/ rsync://bob@daemon-auth:8873/data/bob/ 2>&1)
rc=$?
_check daemon_auth_refuses_another_user \
    '[[ $rc -ne 0 && $rc -ne 124 && "${out}" == *"auth failed"* ]] && _h "[ ! -e /dauth/data/bob ]"' \
    "exit code ${rc}: ${out}"

out=$("${COMPOSE[@]}" logs --no-log-prefix daemon-auth 2>&1)
_check daemon_auth_configuration_is_logged_without_the_password \
    '[[ "${out}" == *"auth users = alice"*"secrets file = /run/rsyncd/rsyncd.secrets"*"hosts allow = 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16"*"[data]"* && "${out}" != *"alice-secret"* ]]' \
    "the log does not show the configuration, or it shows the password: ${out}"

"${COMPOSE[@]}" start daemon-denied > /dev/null 2>&1
# the first answer of the daemon to a push to $1, again until it has started
_daemon_answer() {
    local i out
    for ((i = 0; i < LIMIT; i++)); do
        out=$(_once /source/dir/ "$1" 2>&1)
        if [[ "${out}" == *"@ERROR"* ]]; then
            echo "${out}"
            return 0
        fi
        sleep 1
    done
    echo "${out}"
    return 1
}
out=$(_daemon_answer rsync://daemon-denied:8873/data/)
_check daemon_hosts_allow_refuses_other_clients \
    '[[ "${out}" == *"access denied"* ]] && _h "[ ! -e /ddeny/data/b.txt ]"' \
    "a client outside RSYNCD_HOSTS_ALLOW=192.0.2.1 was not refused: ${out}"

# every combination is refused before the daemon starts, with its message;
# the limit ends a daemon that started although it should not have
_h 'printf "alice:x\n" > /denv/source/rsyncd.secrets'
_daemon_refused() {
    local expected="$1" out rc
    shift
    out=$(timeout "${LIMIT}" "${COMPOSE[@]}" run --rm -T "$@" daemon-env 2>&1)
    rc=$?
    if [[ $rc -eq 0 || $rc -eq 124 || "${out}" != *"${expected}"* || "${out}" == *"alice:x"* ]]; then
        echo "    $*: exit code ${rc}: ${out}"
        return 1
    fi
}
_daemon_refused "invalid RSYNCD_AUTH_USERS entry 'alice;x'" -e "RSYNCD_AUTH_USERS=alice;x" -e RSYNCD_SECRETS_FILE=/source/rsyncd.secrets \
    && _daemon_refused "RSYNCD_AUTH_USERS needs RSYNCD_SECRETS_FILE" -e RSYNCD_AUTH_USERS=alice \
    && _daemon_refused "RSYNCD_SECRETS_FILE is used only with RSYNCD_AUTH_USERS" -e RSYNCD_SECRETS_FILE=/source/rsyncd.secrets \
    && _daemon_refused "the user bob of RSYNCD_AUTH_USERS has no password" -e RSYNCD_AUTH_USERS=bob -e RSYNCD_SECRETS_FILE=/source/rsyncd.secrets \
    && _daemon_refused "invalid line 1 of RSYNCD_SECRETS_FILE /source/served.txt" -e RSYNCD_AUTH_USERS=alice -e RSYNCD_SECRETS_FILE=/source/served.txt \
    && _daemon_refused "cannot read RSYNCD_SECRETS_FILE /source/missing" -e RSYNCD_AUTH_USERS=alice -e RSYNCD_SECRETS_FILE=/source/missing \
    && _daemon_refused "invalid RSYNCD_SECRETS_FILE '/source/x;y'" -e RSYNCD_AUTH_USERS=alice -e "RSYNCD_SECRETS_FILE=/source/x;y" \
    && _daemon_refused "invalid RSYNCD_HOSTS_ALLOW entry '10.0.0.0/8;x'" -e "RSYNCD_HOSTS_ALLOW=10.0.0.0/8;x" \
    && _daemon_refused "RSYNCD_HOSTS_ALLOW applies to the daemon of RSYNCD_MODULES only" -e RSYNCD_MODULES= -e RSYNCD_HOSTS_ALLOW=10.0.0.0/8
rc=$?
_check daemon_invalid_access_settings_are_refused '[[ $rc -eq 0 ]]' "a value of RSYNCD_AUTH_USERS, RSYNCD_SECRETS_FILE or RSYNCD_HOSTS_ALLOW was not refused"

echo "==> mwaeckerlin/rsync:cron"

_h 'echo initial > /cron/source/initial.txt'
_h 'echo extra > /minute/target/extra.txt'
_h 'mkdir /own/source/sub'
"${COMPOSE[@]}" start cron cron-minute cron-own > /dev/null 2>&1

_check cron_initial_run '_wait "[ \"\$(cat /cron/target/initial.txt 2>/dev/null)\" = initial ]"' \
    "initial.txt did not arrive at the start of the container"

# `--check` fills in the environment of that run like the start does; line 5
# of the crontab is the scheduled job
_cron_check() { "${COMPOSE[@]}" run --rm -T --no-deps "$@" 2>&1; }

out=$(_cron_check cron --check --at 2026-09-26T10:30Z)
rc=$?
_check cron_hourly_schedule \
    '[[ $rc -eq 0 && "${out}" == *"/etc/cron.d/rsync:5 next 2026-09-26 11:00 rsync -avP --delete /source/ /target/"* ]]' \
    "exit code ${rc}: ${out}"

out=$(_cron_check -e "RSYNC_SCHEDULE=*/5 * * * *" cron --check --at 2026-09-26T10:31Z)
rc=$?
_check cron_schedule_from_environment \
    '[[ $rc -eq 0 && "${out}" == *"/etc/cron.d/rsync:5 next 2026-09-26 10:35 rsync -avP --delete /source/ /target/"* ]]' \
    "exit code ${rc}: ${out}"

out=$(_cron_check -e "RSYNC_OPTIONS=-a --inplace" cron --check --at 2026-09-26T10:30Z)
rc=$?
_check cron_options_from_environment \
    '[[ $rc -eq 0 && "${out}" == *"/etc/cron.d/rsync:5 next 2026-09-26 11:00 rsync -a --inplace /source/ /target/"* ]]' \
    "exit code ${rc}: ${out}"

out=$(_cron_check -e "RSYNC_SCHEDULE=61 * * * *" cron --check)
rc=$?
_check cron_invalid_schedule_is_refused '[[ $rc -ne 0 && "${out}" == *"/etc/cron.d/rsync:5"* ]]' \
    "exit code ${rc}: ${out}"

# a job every minute: the file arrives at the next full minute at the latest,
# so the limit is two minutes
_h 'echo minute > /minute/source/minute.txt'
_h 'echo sub > /own/source/sub/sub.txt'
_check cron_environment_schedule_runs \
    '_wait "[ -f /minute/target/minute.txt ]" 120 && _h "[ -f /minute/target/extra.txt ]"' \
    "minute.txt did not arrive within two minutes, or extra.txt was deleted although RSYNC_OPTIONS=-a has no --delete"
_check cron_own_crontab_replaces_the_default \
    '_wait "[ -f /own/target/sub.txt ]" 120' \
    "sub.txt of the source directory the own crontab names did not arrive within two minutes"

echo "==> mwaeckerlin/rsync:inotify"

_h 'echo initial > /watch/source/initial.txt'
_h 'mkdir /dir/source/only && echo outside > /dir/source/outside.txt'
_h 'echo keep > /opts/source/keep.txt'
"${COMPOSE[@]}" start watch watch-dir watch-opts watch-fail > /dev/null 2>&1

_check watch_initial_run '_wait "[ -f /watch/target/initial.txt ]"' "initial.txt did not arrive"

_h 'echo new > /watch/source/new.txt'
_check watch_change_is_synchronised '_wait "[ \"\$(cat /watch/target/new.txt 2>/dev/null)\" = new ]"' "new.txt did not arrive"

_h 'mkdir -p /watch/source/sub/deeper && echo deep > /watch/source/sub/deeper/file.txt'
_check watch_new_directory_is_watched '_wait "[ -f /watch/target/sub/deeper/file.txt ]"' "the file in the new directory did not arrive"
_idle watch
_h 'echo later > /watch/source/sub/deeper/later.txt'
_check watch_change_inside_a_new_directory '_wait "[ -f /watch/target/sub/deeper/later.txt ]"' \
    "a change inside a directory created after the start did not arrive"

# the file must have arrived before its deletion can be measured
_h 'echo gone > /watch/source/gone.txt'
_check watch_deletion_is_synchronised \
    '_wait "[ -f /watch/target/gone.txt ]" && _h "rm /watch/source/gone.txt" && _wait "[ ! -e /watch/target/gone.txt ]"' \
    "gone.txt did not arrive, or is still in the target after its deletion"

_idle watch
before=$(_count watch "Synchronising")
_h 'for i in $(seq 1 50); do echo $i > /watch/source/burst-$i; done'
_wait '[ "$(ls /watch/target | grep -c ^burst-)" -eq 50 ]'
_idle watch
runs=$(( $(_count watch "Synchronising") - before ))
_check watch_burst_becomes_one_run '[[ ${runs} -eq 1 ]]' "50 files written at once caused ${runs} runs"

_check watch_dir_synchronises_the_initial_tree '_wait "[ -f /dir/target/outside.txt ]"' "outside.txt did not arrive"
_h 'echo inside > /dir/source/only/inside.txt'
_check watch_dir_change_in_the_watched_directory '_wait "[ -f /dir/target/only/inside.txt ]"' "inside.txt did not arrive"

_check watch_opts_initial_run '_wait "[ -f /opts/target/keep.txt ]"' "keep.txt did not arrive"
_h 'rm /opts/source/keep.txt && echo trigger > /opts/source/trigger.txt'
_check watch_opts_replace_the_defaults \
    '_wait "[ -f /opts/target/trigger.txt ]" && _idle watch-opts && _h "[ -f /opts/target/keep.txt ]"' \
    "RSYNC_OPTIONS=-a must not delete keep.txt"

_wait_count() {
    local i
    for ((i = 0; i < LIMIT; i++)); do
        [[ $(_count "$1" "$2") -ge $3 ]] && return 0
        sleep 1
    done
    return 1
}
_check watch_fail_is_logged '_wait_count watch-fail "Synchronisation failed" 1' "the failed initial run was not logged"
_h 'echo retry > /fail/source/retry.txt'
_check watch_fail_keeps_watching '_wait_count watch-fail "Synchronisation failed" 2 && _running watch-fail' \
    "no second run after a change, or the container ended"

out=$("${COMPOSE[@]}" run --rm -T -e DELAY=abc watch 2>&1)
rc=$?
_check invalid_delay_is_refused '[[ $rc -ne 0 && "${out}" == *"DELAY must be a whole number of seconds"* ]]' \
    "exit code ${rc}: ${out}"

out=$("${COMPOSE[@]}" run --rm -T watch-bare 2>&1)
rc=$?
_check missing_arguments_are_refused '[[ $rc -ne 0 && "${out}" == *"give the source and the destination"* ]]' \
    "exit code ${rc}: ${out}"

out=$("${COMPOSE[@]}" run --rm -T -e WATCH=/nonexistent watch 2>&1)
rc=$?
_check missing_watch_directory_is_refused '[[ $rc -ne 0 && "${out}" == *"/nonexistent"* && "${out}" == *"inotifywait ended"* ]]' \
    "exit code ${rc}: ${out}"

"${COMPOSE[@]}" stop -t 30 watch > /dev/null 2>&1
code=$(docker inspect --format '{{.State.ExitCode}}' "$("${COMPOSE[@]}" ps -a -q watch)")
_check watch_stops_cleanly '[[ ${code} -eq 0 ]]' "exit code ${code} after SIGTERM (137 means docker had to kill it)"

echo ""
echo "==> E2E results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed tests: ${FAILED_NAMES[*]}"
    exit 1
fi
