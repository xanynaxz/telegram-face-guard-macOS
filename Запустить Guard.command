#!/bin/zsh
set -eu
cd "${0:A:h}"
if ! /usr/bin/xcode-select -p >/dev/null 2>&1; then
    print "Подтвердите установку инструментов Apple. После установки Guard продолжит сам."
    /usr/bin/xcode-select --install || true
    until /usr/bin/xcode-select -p >/dev/null 2>&1; do /bin/sleep 3; done
fi
exec /usr/bin/python3 ./guard start
