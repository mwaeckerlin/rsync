# Architecture of mwaeckerlin/rsync

| Entry | Value |
| --- | --- |
| Reader | Administrators who synchronise volumes with the images, developers who change them |
| Subject | The images `mwaeckerlin/rsync`, `mwaeckerlin/rsync:inotify` and `mwaeckerlin/rsync:cron`, their start programs and their test stack |
| Basis | [FEATURES.md](FEATURES.md), [TESTS.md](TESTS.md), [README.md](README.md), `Dockerfile`, `Dockerfile.inotify`, `Dockerfile.cron`, `init.cpp`, `rsync-watch.cpp`, `cron.d/rsync`, `tests/` |
| Date | 2026-10-30 |

The structure follows [arc42](https://arc42.org/). Every external product is named by its function and mapped to its supplier in section 12.2.

## 1. Introduction and Goals

### 1.1 Requirements Overview

Three headless images copy the content of one volume into another with rsync: once, as a daemon that clients push to or pull from, whenever the source changes, or on a schedule. The user story:

1. The administrator mounts a source on `/source` and a destination on `/target`, and starts `mwaeckerlin/rsync` with both as arguments; it synchronises once with `RSYNC_OPTIONS` and ends (F1, F17).
2. With `RSYNCD_MODULES` the same image serves a daemon on port 8873, with optional users, passwords and allowed clients (F18, F20); a configuration of his own is mounted instead where he needs other parameters (F13).
3. `mwaeckerlin/rsync:inotify` synchronises at start and after every change below the watched directories, one run per burst (F6, F7, F8).
4. `mwaeckerlin/rsync:cron` synchronises at start and on `RSYNC_SCHEDULE` (F14, F15).
5. A wrong setting ends the container before anything runs, with a message that names it (F10, F18, F20).

![rsync user story](rsync-user-story.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml rsync-user-story
hide empty description
state "Settings checked" as checked
state "Refused start" as refused
state "One synchronisation" as once
state "Daemon serving" as daemon
state "Watching" as watching
state "Waiting for the schedule" as scheduled
state "Synchronising" as running
[*] --> checked : container start
checked --> refused : invalid setting
checked --> once : mwaeckerlin/rsync
checked --> daemon : RSYNCD_MODULES set
checked --> running : inotify or cron variant
running --> watching : inotify
running --> scheduled : cron
watching --> running : change, DELAY quiet
scheduled --> running : RSYNC_SCHEDULE
once --> [*]
refused --> [*]
@enduml
```

</details>

### 1.2 Quality Goals

| # | Goal | Measured by |
| --- | --- | --- |
| 1 | No shell, no interpreter, no package manager, no root in the images | the image contract (F3) |
| 2 | No value of the environment adds a parameter to the daemon configuration | the refused values of `RSYNCD_MODULES` and of the access settings (F18, F20) |
| 3 | Nothing changed in the source is lost between start and watch | the first run starts once the watches stand (F6) |
| 4 | A setting added later changes nothing in a running deployment | every new variable defaults to empty (F17, F18, F20) |

### 1.3 Stakeholders

| Who | Expects |
| --- | --- |
| Administrator | back up, migrate or mirror volumes with one command, configured in the environment |
| Client of the daemon | a module address, a user and a password where the daemon asks for one |
| Developer of a derived image | a crontab of its own on `mwaeckerlin/rsync:cron` (F16) |

## 2. Architecture Constraints

| Constraint | Consequence |
| --- | --- |
| Images of the family come from `mwaeckerlin/…` | built on the build-only `mwaeckerlin/very-base`, shipped on `mwaeckerlin/scratch` or `mwaeckerlin/cron` |
| The runtime has no shell | the environment is read by static C++ programs, `init` and `rsync-watch`, and by the cron program of `mwaeckerlin/cron` |
| The images run as `somebody` | `/source`, `/target` belong to that user, `/run/rsyncd` has mode `1777`, and data of another owner is synchronised with `--user` |
| Images are built and published by the [shared workflow](#shared-workflow) | the caller holds no build logic |

## 3. Context and Scope

### 3.1 Business Context

![rsync context](rsync-context.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml rsync-context
left to right direction
actor "Administrator" as admin
database "Source volume" as source
node "mwaeckerlin/rsync images" as images
database "Destination volume" as target
node "rsync client or server" as remote
admin --> images : arguments, environment
source --> images : /source
images --> target : /target
remote <--> images : rsync protocol, port 8873
@enduml
```

</details>

| Partner | Exchanged |
| --- | --- |
| Administrator | the arguments of rsync and the settings of [README.md](README.md) |
| Source and destination volume | files, read and written as `somebody` or the user of `--user` |
| rsync client or server | the rsync protocol: a client pushes to or pulls from the daemon, or the image pushes to a server |

### 3.2 Technical Context

| Interface | Protocol | Default |
| --- | --- | --- |
| Daemon | rsync protocol on TCP port 8873 | no daemon; with `RSYNCD_MODULES` no login and every client unless `RSYNCD_AUTH_USERS` and `RSYNCD_HOSTS_ALLOW` are set |
| Change events | inotify of the kernel of the host | the sources among the arguments |
| Log | standard output and standard error | the daemon configuration at start, every run of the watching variant |

## 4. Solution Strategy

| Goal | Answer |
| --- | --- |
| Headless images | a build stage collects rsync, `inotifywait` and their libraries with `tar`; the final stage holds nothing else |
| Settings without a shell | `init` turns `RSYNC_OPTIONS` into arguments or `RSYNCD_MODULES` and the access settings into `/run/rsyncd/rsyncd.conf`, then replaces itself with rsync |
| A daemon configuration that cannot be extended | every name, path, user and host is checked against a fixed set of characters before a line is written |
| Watching without a shell loop | `rsync-watch` reads the events of `inotifywait -m -r`, waits for `DELAY` seconds of quiet and runs rsync |
| Schedule without a shell | `mwaeckerlin/cron` fills `RSYNC_SCHEDULE` and `RSYNC_OPTIONS` into `cron.d/rsync` |

## 5. Building Block View

### 5.1 Whitebox Overall System

![rsync building blocks](rsync-building-blocks.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml rsync-building-blocks
package "mwaeckerlin" {
  package "mwaeckerlin/rsync" {
    component "init" as init
    component "rsync" as rsync
    component "rsync-watch" as watch
    component "inotifywait" as inotify
    component "cron.d/rsync" as crontab
  }
  package "Base images" {
    component "scratch" as scratch
    component "cron" as cron
  }
}
init --> rsync : exec
watch --> inotify : events
watch --> rsync : one run per burst
cron --> crontab : schedule
crontab --> rsync : runs
scratch ..> init : runtime base
@enduml
```

</details>

| Block | Source | Image | Responsibility |
| --- | --- | --- | --- |
| init | `init.cpp` | `mwaeckerlin/rsync` | options of the single run; checks and writes the daemon configuration and the copy of the secrets file; starts rsync |
| rsync | package of the [package distribution](#package-distribution) | all three | the synchronisation and the daemon |
| rsync-watch | `rsync-watch.cpp` | `:inotify` | starts `inotifywait`, waits for `DELAY` seconds of quiet, runs rsync, passes signals on and reaps what rsync leaves |
| inotifywait | package of the [package distribution](#package-distribution) | `:inotify` | reports every change below the watched directories |
| cron.d/rsync | `cron.d/rsync` | `:cron` | the job at start and on `RSYNC_SCHEDULE`, run by the cron program of `mwaeckerlin/cron` |

### 5.2 Settings

| Variable | Image | Default |
| --- | --- | --- |
| `RSYNC_OPTIONS` | all three | `-avP --delete` |
| `RSYNCD_MODULES` | `mwaeckerlin/rsync` | empty: one synchronisation |
| `RSYNCD_AUTH_USERS`, `RSYNCD_SECRETS_FILE`, `RSYNCD_HOSTS_ALLOW` | `mwaeckerlin/rsync` | empty: no login, every client |
| `WATCH`, `DELAY` | `:inotify` | the sources among the arguments, `2` |
| `RSYNC_SCHEDULE` | `:cron` | `0 * * * *` |

## 6. Runtime View

### 6.1 Daemon Start

![rsync daemon start](rsync-daemon-start.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml rsync-daemon-start
participant "Container engine" as engine
participant "init" as init
participant "Secrets file" as secret
participant "/run/rsyncd" as run
participant "rsync" as rsync
engine -> init : start, RSYNCD_MODULES set
init -> init : check modules, users, hosts
init -> secret : read name:password lines
alt invalid setting or missing password
  init -> engine : message, exit code 1
else every value allowed
  init -> run : rsyncd.secrets mode 0600, rsyncd.conf
  init -> engine : configuration in the log, no password
  init -> rsync : exec --daemon --no-detach --port=8873
end
@enduml
```

</details>

### 6.2 A Change in the Watched Directories

`rsync-watch` starts `inotifywait -m -r` on `WATCH` and runs rsync once the watches stand. Every event restarts a wait of `DELAY` seconds; when it ends, one run of rsync starts. An event during a run causes one more run after it. A failed run is logged with the exit code of rsync, and the watch goes on. `docker stop` is passed on to `inotifywait` and a running rsync, and the container ends with exit code 0.

## 7. Deployment View

### 7.1 Stacks

| File | Use |
| --- | --- |
| `docker-compose.yml` | builds the three images; `npm start` synchronises the volume `source` into the volume `target` once, on every change and every hour; no port is published |
| `tests/docker-compose.yml` | the services of the end-to-end suite, each with volumes of its own, and a helper container that writes and reads the files as `somebody` |

### 7.2 Build and Publishing

The [shared workflow](#shared-workflow) builds the three images on every push to `master` and from an hourly check when a base image changed or the images are a week old, runs `npm test` per architecture, and publishes them for amd64 and arm64 to the [image registry](#image-registry) as `latest`, `inotify` and `cron`, each also with `YYYYMMDD`, `<version>` and `<version>-YYYYMMDD`. `mwaeckerlin/rsync:cron` is built after `mwaeckerlin/cron`.

## 8. Cross-cutting Concepts

### 8.1 Security

- The daemon has no login and accepts every client unless `RSYNCD_AUTH_USERS` and `RSYNCD_HOSTS_ALLOW` are set; the examples publish its port on `127.0.0.1` only.
- The secrets file is copied with mode `0600`, and neither the file nor a password reaches the log or an error message.
- `--user 0:0` gives the images root on every mounted volume and is the decision of the administrator.

### 8.2 Ownership

New named volumes on `/source` and `/target` take the ownership of the mount points, which belong to `somebody`. Data that only its owner may read is synchronised with `--user` of that owner; as another user rsync ends with exit code 23.

### 8.3 Tests

`npm test` runs the docs contract, the image contract and the end-to-end suite on real volumes; [TESTS.md](TESTS.md) maps every test to its feature. Every wait of the suite is for a state, with a limit of 60 seconds, 120 for a job that runs every minute.

## 9. Architecture Decisions

| # | Decision | Reason | Cost |
| --- | --- | --- | --- |
| 9.1 | Start programs in C++ | the images have no shell | two programs to compile in a build stage |
| 9.2 | The daemon configuration from the environment, a mounted configuration beside it | most daemons need modules, users and clients only, and a file to mount is no setting | other parameters still need the mounted configuration |
| 9.3 | The secrets file copied at start | rsync refuses a secrets file that others can read, and a docker secret is readable by everybody | one file under `/run/rsyncd` per start |
| 9.4 | The cron variant on `mwaeckerlin/cron` | one cron program for the family, with `--check` and its log | a run that takes longer than the interval runs twice at once |

## 10. Quality Requirements

### 10.1 Quality Scenarios

| # | Stimulus | Expected reaction | Test |
| --- | --- | --- | --- |
| 10.1.1 | fifty files written at once | one run | `watch_burst_becomes_one_run` |
| 10.1.2 | an entry of `RSYNCD_MODULES` with a line break and a parameter | the start stops before the daemon | `daemon_invalid_modules_are_refused` |
| 10.1.3 | a push with a wrong password | `auth failed`, nothing arrives | `daemon_auth_refuses_a_wrong_password` |
| 10.1.4 | a client outside `RSYNCD_HOSTS_ALLOW` | `access denied` | `daemon_hosts_allow_refuses_other_clients` |

## 11. Risks and Technical Debt

### 11.1 Risks

| Risk | Effect | What reduces it |
| --- | --- | --- |
| A daemon published without login | everybody who reaches the port reads and writes the modules | `RSYNCD_AUTH_USERS`, `RSYNCD_HOSTS_ALLOW`, the port on `127.0.0.1` |
| inotify of a network file system | changes written by another host are not reported | watch on the host that writes |
| A scheduled run longer than the interval | two runs write into the same destination | an interval longer than the longest run |

### 11.2 Technical Debt

- The images follow the rolling package of rsync and receive its security fixes only through a rebuild.

## 12. Glossary

### 12.1 Terms

| Term | Meaning |
| --- | --- |
| <a id="module"></a>Module | a named directory the rsync daemon offers, read only or writable |
| <a id="headless"></a>Headless | an image without a shell, without busybox and without perl |
| <a id="shared-workflow"></a>Shared workflow | `mwaeckerlin/scratch/.github/workflows/docker-image.yml`, called by `.github/workflows/docker.yml`, running on the [CI service](#ci-service) |

### 12.2 Logical Designations

<table>
<thead><tr><th>Logical designation</th><th>Description</th><th>Company in the UK</th><th>Company in Switzerland</th></tr></thead>
<tbody>
<tr><td><a id="package-distribution"></a>Package distribution</td><td>Alpine Linux, whose rsync and inotify-tools packages <code>mwaeckerlin/very-base</code> installs</td><td colspan="2">Alpine Linux project, no company</td></tr>
<tr><td><a id="container-engine"></a>Container engine</td><td>Docker Engine, which runs the images and the test stack</td><td colspan="2">Docker, Inc.</td></tr>
<tr><td><a id="image-registry"></a>Image registry</td><td>Docker Hub, where the images are published</td><td colspan="2">Docker, Inc.</td></tr>
<tr><td><a id="ci-service"></a>CI service</td><td>GitHub Actions, which runs the shared workflow</td><td colspan="2">GitHub, Inc.</td></tr>
</tbody>
</table>
