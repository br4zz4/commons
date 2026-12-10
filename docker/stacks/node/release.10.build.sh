#!/bin/sh
set -eu
npm run build --if-present
npm prune --omit=dev --no-audit --no-fund
useradd "$RELEASE_USER" --create-home --shell /bin/bash
