#!/bin/sh
set -eu
npm ci --cache /cache/deps/npm --no-audit --no-fund
mkdir -p node_modules
