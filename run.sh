#!/usr/bin/env sh

zig build run -- test.c --keep-intermediates -lm
./test
echo "return code: $?"
