#!/bin/sh
set -eu
apt-get update -qq
apt-get install --no-install-recommends -y build-essential git python3
rm -rf /var/lib/apt/lists /var/cache/apt/archives
