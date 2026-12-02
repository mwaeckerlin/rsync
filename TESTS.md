# Tests

Register of all tests, grouped by kind and sorted by the [FEATURES.md](FEATURES.md) number each test covers. `npm test` runs everything; the guard `tests/docs-contract.sh` fails when a feature has no test entry here, when a test listed here does not exist in its script, or when a test is left out.

The e2e stack (`tests/docker-compose.yml`) gives every long-running service of the watching and the scheduled variant volumes of its own, so no test triggers another. A foreign `alpine` container writes and reads the files, as the unprivileged user of the images. Every wait is for a state — a file present, every started run ended — with a limit that turns a defect into a failure instead of a hang: 60 seconds, and 120 seconds for a job that runs every minute, whose next full minute can be up to 60 seconds away.

## E2E — synchronisation of real volumes (`tests/run-e2e.sh`)

- **F1** `tests/run-e2e.sh` › once_copies_the_tree — a file and a file in a subdirectory arrive with their content.
- **F1** `tests/run-e2e.sh` › once_deletes_what_the_source_lost — a file deleted in the source disappears in the destination, the others stay.
- **F1** `tests/run-e2e.sh` › once_dry_run_changes_nothing — with `-n` a new file does not arrive.
- **F2** `tests/run-e2e.sh` › once_own_options_replace_the_defaults — with `--entrypoint /usr/bin/rsync` and `-a` a file only the destination has stays, because `--delete` is gone.
- **F4** `tests/run-e2e.sh` › once_copies_the_tree — the new named volumes on `/source` and `/target` are written by the unprivileged user.
- **F5** `tests/run-e2e.sh` › once_foreign_data_is_refused_to_the_default_user — a directory with mode 700 of uid 4321 ends the default run with exit code 23.
- **F5** `tests/run-e2e.sh` › once_runs_as_the_owner_of_the_data — with `--user 4321:4321` the same file arrives, owned by 4321.
- **F6** `tests/run-e2e.sh` › watch_initial_run — a file written before the start arrives.
- **F6** `tests/run-e2e.sh` › watch_change_is_synchronised, watch_deletion_is_synchronised — a new file arrives; a file that has arrived disappears once it is deleted in the source.
- **F6** `tests/run-e2e.sh` › watch_new_directory_is_watched, watch_change_inside_a_new_directory — a directory created after the start is watched, a later change inside it arrives.
- **F7** `tests/run-e2e.sh` › watch_burst_becomes_one_run — fifty files written at once cause exactly one run.
- **F8** `tests/run-e2e.sh` › watch_initial_run — without `WATCH` the source given as argument is watched.
- **F8** `tests/run-e2e.sh` › watch_dir_synchronises_the_initial_tree, watch_dir_change_in_the_watched_directory — with `WATCH=/source/only` a change in that directory starts a run of the whole source.
- **F9** `tests/run-e2e.sh` › watch_opts_initial_run, watch_opts_replace_the_defaults — with `RSYNC_OPTIONS=-a` a file deleted in the source stays in the destination.
- **F10** `tests/run-e2e.sh` › invalid_delay_is_refused, missing_arguments_are_refused, missing_watch_directory_is_refused — non-zero exit code and the message naming the cause.
- **F11** `tests/run-e2e.sh` › watch_fail_is_logged, watch_fail_keeps_watching — a destination the user cannot write is logged as failed, and the next change starts another run while the container keeps running.
- **F12** `tests/run-e2e.sh` › watch_stops_cleanly — `docker stop` ends the container with exit code 0.
- **F13** `tests/run-e2e.sh` › daemon_receives_a_push — a daemon with a module on `/target` receives a directory that `mwaeckerlin/rsync` pushes to `rsync://daemon:8873/data/`.
- **F14** `tests/run-e2e.sh` › cron_initial_run — a file written before the start arrives through the run at the start of the container.
- **F14** `tests/run-e2e.sh` › cron_hourly_schedule — `--check` accepts the crontab with the defaults filled in, and after 10:30 its next run is 11:00 with `rsync -avP --delete /source/ /target/`.
- **F15** `tests/run-e2e.sh` › cron_schedule_from_environment, cron_options_from_environment — with `RSYNC_SCHEDULE=*/5 * * * *` the next run after 10:31 is 10:35; with `RSYNC_OPTIONS=-a --inplace` the job is `rsync -a --inplace /source/ /target/`.
- **F15** `tests/run-e2e.sh` › cron_invalid_schedule_is_refused — `RSYNC_SCHEDULE=61 * * * *` ends with a non-zero exit code and names `/etc/cron.d/rsync:5`.
- **F15** `tests/run-e2e.sh` › cron_environment_schedule_runs — a container with `RSYNC_SCHEDULE=* * * * *` and `RSYNC_OPTIONS=-a` brings a new file within two minutes and keeps a file only the destination has.
- **F16** `tests/run-e2e.sh` › cron_own_crontab_replaces_the_default — an image derived with its own crontab that synchronises `/source/sub/` every minute brings a file of that directory within two minutes.
- **F17** `tests/run-e2e.sh` › once_options_from_environment — with `RSYNC_OPTIONS=-a` a new file arrives and a file only the destination has stays, because `--delete` is gone.
- **F18** `tests/run-e2e.sh` › daemon_modules_from_environment — a daemon with `RSYNCD_MODULES=data=/target:rw files=/source` receives a directory that `mwaeckerlin/rsync` pushes to `rsync://daemon-env:8873/data/`.
- **F18** `tests/run-e2e.sh` › daemon_read_only_module_refuses_a_push, daemon_read_only_module_serves_its_files — a push into the module `files` without `:rw` fails and leaves its files as they are; a pull from it brings its file.
- **F18** `tests/run-e2e.sh` › daemon_configuration_is_logged — the container log shows both modules with their paths and `read only = no` and `read only = yes`.
- **F18** `tests/run-e2e.sh` › daemon_invalid_modules_are_refused — an entry with a newline and a parameter or a section after it, a relative path, a `;` in the path, the mode `:rx`, a name with a space, the name `global` and a name given twice each end the container with a non-zero exit code and `invalid RSYNCD_MODULES entry`, before a daemon starts.
- **F20** `tests/run-e2e.sh` › daemon_auth_accepts_the_password — a daemon with `RSYNCD_AUTH_USERS=alice`, a secrets file of mode 644 in `RSYNCD_SECRETS_FILE` and the private networks in `RSYNCD_HOSTS_ALLOW` receives a push of `alice` with her password.
- **F20** `tests/run-e2e.sh` › daemon_auth_refuses_a_wrong_password, daemon_auth_refuses_another_user — a wrong password and the user `bob`, who is not in the list, end with `auth failed`, and nothing arrives.
- **F20** `tests/run-e2e.sh` › daemon_auth_configuration_is_logged_without_the_password — the log shows `auth users`, `secrets file` with the path of the copy and `hosts allow`, and never the password.
- **F20** `tests/run-e2e.sh` › daemon_hosts_allow_refuses_other_clients — a daemon with `RSYNCD_HOSTS_ALLOW=192.0.2.1` answers a client of the stack with `access denied`, and nothing arrives.
- **F20** `tests/run-e2e.sh` › daemon_invalid_access_settings_are_refused — a user with `;`, users without a secrets file, a secrets file without users, a user without a password line, a line that is not `name:password`, a missing secrets file, a secrets path with `;`, a host entry with `;`, and `RSYNCD_HOSTS_ALLOW` without `RSYNCD_MODULES` each end the container with a non-zero exit code and their message, before a daemon starts and without printing a password.

## Image contract (`tests/image-contract.sh`)

- **F1** `tests/image-contract.sh` › init_entrypoint — `mwaeckerlin/rsync` starts `/usr/bin/init`, which runs rsync with the default options of F17.
- **F3** `tests/image-contract.sh` › _no_interpreter, no_package_manager, unprivileged_user — no `sh`, `bash`, `busybox` or `perl` starts, `apk` is absent, and all three images run as `somebody`.
- **F3** `tests/image-contract.sh` › holds_rsync, holds_init, holds_inotifywait, holds_entrypoint, entrypoint — the programs are in the images, and the watching image starts `rsync-watch`.
- **F3** `tests/image-contract.sh` › starts_rsync, starts_inotifywait — `rsync` and `inotifywait` start in the images, so none of their libraries is missing.
- **F4** `tests/image-contract.sh` › source_writable, target_writable — `/source` and `/target` belong to the uid and gid of `somebody`.
- **F14** `tests/image-contract.sh` › holds_cron, holds_schedule, cron_entrypoint — the cron variant carries the cron program and `/etc/cron.d/rsync`, and starts `cron`.
- **F15** `tests/image-contract.sh` › default_schedule, default_cron_options — the image carries `RSYNC_SCHEDULE=0 * * * *` and `RSYNC_OPTIONS=-avP --delete`.
- **F17** `tests/image-contract.sh` › default_options — `mwaeckerlin/rsync` carries `RSYNC_OPTIONS=-avP --delete`.
- **F18** `tests/image-contract.sh` › default_modules, daemon_directory_writable — `mwaeckerlin/rsync` carries `RSYNCD_MODULES` empty, and `/run/rsyncd` with the mode `1777`, so the configuration is written under every `--user`.
- **F20** `tests/image-contract.sh` › default_auth_users, default_secrets_file, default_hosts_allow — `mwaeckerlin/rsync` carries `RSYNCD_AUTH_USERS`, `RSYNCD_SECRETS_FILE` and `RSYNCD_HOSTS_ALLOW` empty.

## Workflow contract

- **F19** `tests/pipeline-contract.sh` › test_reads_built_image — no npm script named `test` or `test:*`, no pre or post script and no script they call with `npm run` builds an image, so the test step of the pipeline tests the image of its build step (regression: `npm run build` inside `test:image` built the image a second time and resolved its parent images again).
- **F19** `tests/workflow-contract.sh` of `mwaeckerlin/scratch` — the reusable workflow selects exactly the images a repository publishes and the tags it writes; this repository calls it from `.github/workflows/docker.yml`.

## Docs contract (`tests/docs-contract.sh`)

- **F1–F20** `tests/docs-contract.sh` › unique_feature_numbers, every_feature_tested, no_dangling_references, every_listed_test_exists, no_skipped_tests — every feature of `FEATURES.md` carries an entry here, every number used here exists as a feature, every test named here exists, no number is defined twice and no test is left out.

## Runner contracts

These contracts check the test tools with synthetic Docker results; they do not replace the real image and E2E checks. Run them with `npm run test:ownership`.

- `tests/stack-ownership.sh` checks the actual runner and cleanup helpers with a fake Docker command. Failed container, volume or network listings, foreign owners, missing owner labels and mixed ownership leave the stack untouched. The volume/network cases include stacks with no containers and a successful cleanup control for owned resources. A held lock prevents a second invocation from changing the stack.
- `tests/stack-ownership.sh` checks that failed initial cleanup stops startup, successful cleanup preserves a successful result, failed final cleanup makes a successful run fail, and an existing failure keeps its exit status. Image lookup failure is distinct from a successful empty listing; cleanup removes only the test image tags it owns.
- `tests/images.sh` builds private test tags derived from the checkout path, passes those tags to the image contracts for all three variants, and removes them after success or failure. The ownership suite checks the exact image arguments, failed lookup/removal, contract exit status and the lock held through the operation.
- The ownership contract checks that the client fixture runs without root. The real E2E checks retain the default user, explicitly selected data owner, watch, daemon and schedule variants.
- **F3** `tests/stack-ownership.sh` exercises Docker statuses `127`, `126`, `125` and `0` through the interpreter probes of `tests/image-contract.sh`. Only `127` proves absence; a runnable program or a failed probe fails the headless check.

- `tests/stack-ownership.sh`: `run_stops_before_any_test_when_the_stack_create_fails` and `run_stops_before_any_test_when_the_stack_up_fails` check that failed service creation or helper startup prevents subsequent transfer tests and still cleans up the owned stack.

Run the full regression with `npm test`; individual groups have their own package.json scripts.
