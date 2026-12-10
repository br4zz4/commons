#!/bin/sh
set -eu
mv /source/node_modules /node_modules
chown -R 1000:1000 /node_modules
