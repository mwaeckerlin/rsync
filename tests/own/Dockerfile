# the cron variant with an own crontab, as the README shows it; the compose
# file passes the cron variant that this checkout built
ARG PARENT
FROM ${PARENT}
COPY rsync /etc/cron.d/rsync
# the user of the image under test, as the cron variant runs
USER ${RUN_USER}
