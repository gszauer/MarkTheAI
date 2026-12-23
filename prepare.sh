#!/bin/sh
set -eu
cd "$(dirname "$0")"
pkg-config --exists Qt6Core || { echo "Install Qt 6 Core development files and pkg-config." >&2; exit 1; }
"${CXX:-c++}" -O2 -std=c++20 -fPIC grader/main.cpp $(pkg-config --cflags --libs Qt6Core) -o grader/check
