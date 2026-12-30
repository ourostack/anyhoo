#!/bin/sh
# Gets ouro-devicehub, which moves the Duo's hinge (ourostack/ouro-ui-apple), at the version the app resolves.
#   source   fetches it to $RUNNER_TEMP/ouro-ui-apple and prints `key=`, its cache key: the helper's own source,
#            the package file, the Xcode and the CPU, so an Ouro release that leaves the helper alone compiles nothing.
#   compile  compiles it to $RUNNER_TEMP/hinge/ouro-devicehub, the path the cache keeps.
# Compiled beside a booting simulator it took 6 to 9 min of a hinge shard's time (run 52284332662), so app.yml's build
# job compiles it on main and the shards take it from the cache; one that misses compiles its own.
set -eu
src="$RUNNER_TEMP/ouro-ui-apple"
case "${1:-}" in
  source)
    # A pinned `revision:`, or its `exactVersion:`.
    rev="$(awk '/^  OuroUIApple:/ { f = 1; next } f && /^  [A-Za-z]/ { exit }
      f && $1 == "revision:" { print $2; exit } f && $1 == "exactVersion:" { print "v" $2; exit }' project.yml)"
    [ -n "$rev" ] || { echo "::error::could not read OuroUIApple's revision or exactVersion from project.yml" >&2; exit 1; }
    echo "ouro-devicehub from ourostack/ouro-ui-apple $rev" >&2
    git init -q "$src"
    git -C "$src" fetch -q --depth 1 https://github.com/ourostack/ouro-ui-apple "$rev"
    git -C "$src" checkout -q FETCH_HEAD
    library="$(git -C "$src" rev-parse HEAD:Sources/OuroDeviceHub)"
    command="$(git -C "$src" rev-parse HEAD:Sources/ouro-devicehub)"
    package="$(git -C "$src" rev-parse HEAD:Package.swift)"
    echo "key=ouro-devicehub-$(uname -m)-$GATEFOLD_XCODE_ID-$library-$command-$package"
    ;;
  compile)
    cd "$src"
    swift build -c release --product ouro-devicehub >&2
    bin="$(swift build -c release --show-bin-path)"
    mkdir -p "$RUNNER_TEMP/hinge"
    cp "$bin/ouro-devicehub" "$RUNNER_TEMP/hinge/ouro-devicehub"
    ;;
  *) echo "usage: ci-hinge-helper.sh source|compile" >&2; exit 2 ;;
esac
