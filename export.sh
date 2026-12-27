#!/bin/sh
# Copies the LaraKube CLI and the runner's entrypoint into a folder, for a job whose own container is
# another image (a builder, which holds a framework's installer). That job starts this image first,
# runs this script into a shared volume, then runs the entrypoint from there. The CLI that touches
# the job's credentials is this image's, pinned like every other job's.
set -eu
target="${1:?usage: larakube-runner-export <folder>}"
cp /usr/local/bin/larakube /usr/local/bin/larakube-runner "$target/"
