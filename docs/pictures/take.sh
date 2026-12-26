#!/bin/sh -e
# Takes the README's pictures from the pages beside this file, for light and for dark pages. Needs Google Chrome.
cd "$(dirname "$0")"
profile=$(mktemp -d)
trap 'rm -rf "$profile"' EXIT
for picture in banner:380 speed:506 accuracy:658; do
  for look in light dark; do
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --mute-audio --hide-scrollbars \
      --user-data-dir="$profile" --window-size=1200,${picture#*:} --force-device-scale-factor=2 --virtual-time-budget=8000 \
      --default-background-color=00000000 --screenshot="$PWD/${picture%:*}-$look.png" "file://$PWD/${picture%:*}.html#$look"
  done
done
