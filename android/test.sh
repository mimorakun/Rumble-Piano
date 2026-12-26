#!/bin/bash
# Runs the playback logic tests on a computer. Needs only a JDK.
set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
javac -encoding UTF-8 -d "$out" app/src/main/java/io/github/mimorakun/rumblepiano/core/*.java tests/CoreTest.java
java -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$out" CoreTest
