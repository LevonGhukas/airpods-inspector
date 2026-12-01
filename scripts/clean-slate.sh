#!/usr/bin/env bash
# clean-slate.sh: reset every software layer between your AirPods and your devices, then check
# whether an earbud that stopped communicating comes back.
#
#   ./scripts/clean-slate.sh            # test the left earbud
#   ./scripts/clean-slate.sh right      # test the right earbud
#
# If everything resettable in software has been reset and the earbud is still silent, a software
# or pairing cause is ruled out as far as a user can rule it out, and a hardware fault inside the
# earbud is strongly indicated. If it comes back, it was a software/pairing state.
#
# What this script CHANGES (each step asks first):
#   - you forget the AirPods on this Mac (System Settings) and on your iPhone/iPad;
#   - it restarts the Mac's Bluetooth service (needs your admin password; all Bluetooth devices
#     disconnect for a few seconds and reconnect by themselves);
#   - you reset the AirPods with the case, then pair them again.
# What it does NOT do: delete Bluetooth preference files, touch other devices' pairings,
# change firmware, or send anything to the AirPods.
set -euo pipefail

cd "$(dirname "$0")/.."

# This script changes pairings: every confirmation must come from a person, not a pipe.
if [[ ! -t 0 ]]; then
    echo "clean-slate.sh must be run interactively in a terminal (its confirmations cannot be piped)." >&2
    exit 2
fi

BUD="${1:-left}"
if [[ "$BUD" != "left" && "$BUD" != "right" ]]; then
    echo "Usage: $0 [left|right]" >&2
    exit 2
fi

# Output folder (git-ignored). CLEAN_SLATE_OUT overrides it, e.g. for testing.
OUT="${CLEAN_SLATE_OUT:-clean-slate-$(date +%Y%m%d-%H%M%S)}"
NOTES="$OUT/notes.txt"

bold() { printf '\n\033[1m%s\033[0m\n' "$*"; }
note() { printf '%s  %s\n' "$(date '+%H:%M:%S')" "$*" >> "$NOTES"; }
pause() { read -r -p "  Press Enter when done… " _; }
confirm() {
    local answer
    read -r -p "  $1 [y/N] " answer
    [[ "$answer" == "y" || "$answer" == "Y" ]]
}

# --- Build the read-only CLI used for measurements ------------------------------------------
bold "Preparing (building the measurement tool)…"
swift build -c release --product airpods-inspector-cli >/dev/null
CLI="$(swift build -c release --show-bin-path)/airpods-inspector-cli"

# Prints the earbud status; sets STATUS_RC (0 heard, 3 paired but not heard, 4 not paired).
measure() {
    local hours="$1"
    STATUS_RC=0
    STATUS_OUT="$("$CLI" --hours "$hours" --earbud-status "$BUD" 2>/dev/null)" || STATUS_RC=$?
}
field() { printf '%s\n' "$STATUS_OUT" | sed -n "s/^$1=//p"; }

cat <<EOF

AirPods clean slate: testing the $BUD earbud
───────────────────────────────────────────
This resets the pairing state on the Mac, the iPhone and the AirPods, then checks whether the
$BUD earbud communicates over Bluetooth again. It takes about 10 minutes.

You will need: the AirPods and case, your iPhone, and your Mac admin password (for step 3).
Results and notes are saved in: $OUT/
EOF
confirm "Start?" || { echo "Cancelled. Nothing was changed."; exit 0; }
mkdir -p "$OUT"
note "Clean slate started for the $BUD earbud."

# --- 1. Before -------------------------------------------------------------------------------
bold "1/7  Recording the current state (before)…"
echo "  Open the case lid next to the Mac now, with both earbuds inside."
sleep 15
"$CLI" --hours 144 --json "$OUT/airpods-report-before.json" --html "$OUT/airpods-report-before.html" >/dev/null 2>&1 \
    || echo "  (Full report could not be written; continuing.)"
measure 1
BEFORE_RC=$STATUS_RC
echo "  $BUD earbud: radio=$(field radio), primary earbud reports it as: $(field aacp_state), latest: $(field latest_reading)"
note "BEFORE: $(echo "$STATUS_OUT" | tr '\n' ' ')"

# --- 2. Forget on the Mac --------------------------------------------------------------------
bold "2/7  Forget the AirPods on this Mac"
cat <<'EOF'
  System Settings › Bluetooth opens now.
  Click ⓘ next to your AirPods › "Forget This Device…" › confirm.
  Note: macOS may offer to remove them from all devices signed in with your Apple ID. That is
  fine for a clean slate; you will pair them again in step 6.
EOF
if confirm "Open Bluetooth settings now?"; then
    open "x-apple.systempreferences:com.apple.BluetoothSettings" || echo "  Open System Settings › Bluetooth manually."
    pause
    echo "  Checking that the Mac no longer lists the AirPods…"
    for _ in 1 2 3 4 5 6; do
        measure 0.1
        [[ $STATUS_RC -eq 4 ]] && break
        sleep 5
    done
    if [[ $STATUS_RC -eq 4 ]]; then
        echo "  ✓ The AirPods are no longer paired with this Mac."
        note "Mac: AirPods forgotten (verified)."
    else
        echo "  ⚠︎ The Mac still lists the AirPods. Continuing, but the clean slate is incomplete."
        note "Mac: AirPods still listed after forget attempt."
    fi
else
    note "Mac: forget skipped by user."
fi

# --- 3. Restart the Mac's Bluetooth service ---------------------------------------------------
bold "3/7  Restart the Mac's Bluetooth service"
cat <<'EOF'
  Runs: sudo pkill bluetoothd   (macOS restarts the service automatically)
  All Bluetooth devices disconnect for a few seconds. A Bluetooth keyboard/mouse reconnects by itself.
EOF
if confirm "Restart Bluetooth now?"; then
    if sudo pkill bluetoothd; then
        echo "  Waiting for Bluetooth to come back…"
        sleep 10
        note "Mac: bluetoothd restarted."
    else
        echo "  ⚠︎ Could not restart bluetoothd. Continuing."
        note "Mac: bluetoothd restart failed."
    fi
else
    note "Mac: Bluetooth restart skipped by user."
fi

# --- 4. iPhone / iPad ------------------------------------------------------------------------
bold "4/7  On your iPhone (and any iPad)"
cat <<'EOF'
  a) Settings › Bluetooth › ⓘ next to the AirPods › Forget This Device (skip if not listed).
  b) Restart the iPhone (power off, wait 30 s, power on).
EOF
pause
note "iPhone: forget + restart done by user."

# --- 5. Reset the AirPods ----------------------------------------------------------------------
bold "5/7  Reset the AirPods (Apple's steps for AirPods 4, support.apple.com/en-us/118531)"
cat <<'EOF'
  1. Both earbuds in the case, close the lid, wait 30 seconds.
  2. Open the lid.
  3. Double-tap the front of the case while the status light is on.
  4. Double-tap again when the light flashes white.
  5. Double-tap a third time when the light flashes faster.
  6. Success looks like: the light flashes AMBER, then flashes WHITE.
  (Other AirPods models: follow the link above for your model.)
EOF
pause
echo "  What did the light do?"
echo "    1) flashed amber, then white (reset completed)"
echo "    2) something else"
read -r -p "  Enter 1 or 2: " RESET_ANSWER
if [[ "$RESET_ANSWER" == "1" ]]; then
    RESET_DONE="yes"
else
    RESET_DONE="no"
    read -r -p "  Describe briefly what the light did: " RESET_DESC
    note "AirPods reset: did NOT complete. Light: ${RESET_DESC:-not described}"
fi
[[ "$RESET_DONE" == "yes" ]] && note "AirPods reset: completed (amber → white)."

# --- 6. Pair again ----------------------------------------------------------------------------
bold "6/7  Pair the AirPods again"
cat <<'EOF'
  Open the lid next to your iPhone and follow the setup card on screen.
  On the Mac they usually appear automatically via iCloud; otherwise pair them in
  System Settings › Bluetooth.
EOF
pause
note "Pairing: done by user."

# --- 7. After ---------------------------------------------------------------------------------
bold "7/7  Checking the $BUD earbud (after)"
echo "  Keep the lid OPEN next to the Mac with both earbuds inside. Checking for up to 2 minutes…"
HEARD="no"
for _ in $(seq 1 12); do
    sleep 10
    measure 0.25
    if [[ $STATUS_RC -eq 0 ]]; then HEARD="yes"; break; fi
    printf '.'
done
echo
note "AFTER: $(echo "$STATUS_OUT" | tr '\n' ' ')"
"$CLI" --hours 1 --json "$OUT/airpods-report-after.json" --html "$OUT/airpods-report-after.html" >/dev/null 2>&1 \
    || echo "  (Full report could not be written.)"

bold "Result"
if [[ "$HEARD" == "yes" ]]; then
    VERDICT="The $BUD earbud communicates over Bluetooth again after the clean slate. The fault was a software/pairing state (or the earbud recovered while charging). Use the AirPods normally and watch for a recurrence."
elif [[ $STATUS_RC -eq 4 ]]; then
    VERDICT="The AirPods are not paired with this Mac, so the $BUD earbud could not be checked. Pair them (System Settings › Bluetooth) and run: swift run airpods-inspector-cli --hours 0.25 --earbud-status $BUD"
else
    VERDICT="After resetting the Mac pairing, the Mac Bluetooth service, the iPhone pairing and the AirPods (reset completed: $RESET_DONE), the $BUD earbud is still not heard over Bluetooth (primary earbud reports it as: $(field aacp_state)). Software and pairing causes are ruled out as far as a user can rule them out; a hardware fault inside the $BUD earbud is strongly indicated (battery not accepting charge, or earbud electronics not starting). Next: a 12–24 h charge with the Overnight Watch, then Apple service with the reports in $OUT/."
fi
echo "  $VERDICT" | fold -s -w 96
note "VERDICT: $VERDICT"
echo
echo "  Before/after reports and notes: $OUT/"
[[ $BEFORE_RC -eq 0 ]] && echo "  (Note: the earbud was already heard before the clean slate.)"
exit 0
