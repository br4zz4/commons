#!/bin/sh
set -eu
install -d /home/agent
for name in .mix .hex; do
  [ ! -d "/root/$name" ] || mv "/root/$name" "/home/agent/$name"
done
