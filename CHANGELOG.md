- 2026-12-01 **1.3.5**
    - `npm test` no longer builds the product image before its checks, which build their own private test image; the extra build resolved the parent images again and could build the whole image a second time in the pipeline

- 2026-12-01 **1.3.4**
    - Test cleanup also verifies ownership of idle volumes and networks. Resources without matching ownership are retained and make the test run fail.
    - Publication instructions use the GitHub run ID in architecture tags and explain that these staging tags remain in the registry.
    - Failed service creation or helper startup now stops the E2E runner before the transfer tests and still performs checked cleanup.
    - Test runners use private image tags and ownership-checked stacks, preserve foreign resources and report cleanup failures. The transfer client fixture runs without root; data-owner and permission checks remain active.
    - Interpreter absence is accepted only on Docker exit `127`; failed probes no longer pass the headless contract.
    - The guide explains how to choose a single transfer, daemon, watch or schedule, with administration and development in separate sections.

- 2026-11-30 **1.3.3**
    - The rsync daemon of `RSYNCD_MODULES` asks for a user and a password with `RSYNCD_AUTH_USERS` and the passwords of `RSYNCD_SECRETS_FILE`, such as a docker secret, and accepts only the clients of `RSYNCD_HOSTS_ALLOW`; all three are empty by default, so a running daemon changes nothing on an update, and a mounted configuration keeps working
        - the password never appears in the log, and every value that could add a parameter of its own stops the start with the name of the setting
    - The examples of the README publish the daemon on `127.0.0.1` only
    - The architecture of the images is described in `ARCHITECTURE.md`, with its diagrams
    - The README says when the images are rebuilt: on every push, on demand, and every hour when a base image changed or the images are a week old, and under which tags they are published

- 2026-10-22 **1.3.2**
    - `mwaeckerlin/rsync` takes its options from `RSYNC_OPTIONS`, as the watching and the scheduled variant do, default `-avP --delete`
    - `mwaeckerlin/rsync` serves an rsync daemon with the modules of `RSYNCD_MODULES`, without a configuration file to mount; an entry that could add parameters of its own is refused at start, and a mounted configuration keeps working

- 2026-09-26 **1.3.1**
    - The image is headless: it contains rsync and its libraries only, without a shell, an interpreter or a package manager, and it runs as an unprivileged user instead of root
    - Data that only its owner may read is synchronised by running the container as that owner with `--user`; the README explains when root would be needed and what it costs
    - `/source` and `/target` are prepared as mount points, so new named volumes mounted there are writable without preparation
    - The rsync daemon runs from the same image, with a configuration of your own
    - New variant `mwaeckerlin/rsync:inotify` keeps a destination synchronised: one run at start, then a run whenever a file below the watched directories changes, with many changes at once collected into one run
        - configurable options, watched directories and the quiet time before a run
        - a failed run is logged and the watch goes on; configuration errors stop the container with a message that names the cause; `docker stop` ends it cleanly
    - New variant `mwaeckerlin/rsync:cron` synchronises on a schedule, at the start of the container and every hour; `RSYNC_SCHEDULE` sets another cron expression and `RSYNC_OPTIONS` other options, and an image derived from it brings its own crontab for other paths
    - `npm test` runs the whole suite: what the images contain, and real volumes synchronised once, on change, on a schedule, through the daemon, as a foreign owner, and with every configuration error
    - What the images do is written down in `FEATURES.md`, which test covers it in `TESTS.md`

- 2018-12-17 **1.3.0**
    - Built on the base image `mwaeckerlin/very-base`

- 2018-11-14 **1.2.0**
    - Smaller image: rsync installed without package cache

- 2017-10-03 **1.1.0**
    - Documentation of dry runs and of own options

- 2017-09-28 **1.0.0**
    - Image that runs `rsync -avP --delete` with the options and arguments given after the image name
