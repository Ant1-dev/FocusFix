#!/bin/zsh
# Builds the probe with the standalone Command Line Tools
# (the full Xcode toolchain is blocked until the Xcode license is accepted).
set -e
cd "$(dirname "$0")"
DEVELOPER_DIR=/Library/Developer/CommandLineTools swiftc -O -swift-version 5 probe.swift -o probe
echo "built: $(pwd)/probe"
