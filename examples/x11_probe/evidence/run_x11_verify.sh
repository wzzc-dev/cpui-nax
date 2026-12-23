#!/bin/sh
# xvfb-run verification of the cpui-nax X11 backend.
# Starts the probe (autoquit 6s), clicks the counter button at 100,130,
# clicks the text field at 200,210, presses Return, resizes to 500x350,
# then reports. Window id is read from the probe's stage-8 print.
set -u
PROBE=/tmp/x11probe/x11_probe
DRIVER=/tmp/cbdrive
OUT=/tmp/x11verify
mkdir -p "$OUT"
rm -f "$OUT"/x11_probe_frame.png "$OUT"/x11_probe_resized.png "$OUT"/probe.log

Xvfb :99 -ac -screen 0 1024x768x24 >/tmp/xvfb.log 2>&1 &
XVFB_PID=$!
trap 'kill $XVFB_PID 2>/dev/null' EXIT INT TERM
sleep 1
export DISPLAY=:99
export X11_PROBE_AUTOQUIT=8

cd "$OUT"
"$PROBE" > probe.log 2>&1 &
PROBE_PID=$!
sleep 2
XW=$(grep -o 'x11: window [0-9]*' probe.log | head -1 | grep -o '[0-9]*$' || true)
echo "window id: $XW"
if [ -z "$XW" ]; then echo "no window id found"; cat probe.log; exit 1; fi

"$DRIVER" click "$XW" 75 130 1
sleep 1
"$DRIVER" click "$XW" 280 176 1
sleep 1
"$DRIVER" key "$XW" 0xff0d
sleep 1
"$DRIVER" resize "$XW" 500 350
wait "$PROBE_PID" 2>/dev/null
echo "probe exit: $?"
echo "=== probe log ==="
cat probe.log
echo "=== artifacts ==="
ls -la "$OUT"/*.png 2>/dev/null || echo "no PNGs"
file "$OUT"/*.png 2>/dev/null || true
