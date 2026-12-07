#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Standalone Command Line Tools includes Swift Testing outside the usual Xcode search paths.
developer_dir="$(xcode-select -p)"
clt_tools="$developer_dir/Library/Developer"
if [[ -d "$clt_tools/Frameworks/Testing.framework" ]]; then
    exec swift test --disable-xctest \
        -Xswiftc -F -Xswiftc "$clt_tools/Frameworks" \
        -Xlinker "-F$clt_tools/Frameworks" \
        -Xlinker -rpath -Xlinker "$clt_tools/Frameworks" \
        -Xlinker -rpath -Xlinker "$clt_tools/usr/lib" "$@"
fi

exec swift test --disable-xctest "$@"
