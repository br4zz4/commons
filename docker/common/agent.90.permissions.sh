#!/bin/sh
set -eu
getent group 1000 >/dev/null || groupadd --gid 1000 agent
getent passwd 1000 >/dev/null || useradd --uid 1000 --gid 1000 --no-create-home --home-dir /home/agent --shell /bin/bash agent
for dir in /home/agent /opt/kandev /run/kandev/home /workspace /var/lib/kandev; do
  mkdir -p "$dir"
  chown -R 1000:1000 "$dir"
done
chown 1000:1000 /run/kandev
chmod a+x /root
for dir in ${DEPS_PATHS-}; do
  [ ! -d "$dir" ] || chown -R 1000:1000 "$dir"
done
