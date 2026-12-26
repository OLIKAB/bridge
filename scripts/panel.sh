#!/bin/bash
# Drives the installed Bridge from a script, to look at a change in the real panel (the check-panel skill).
#
#   ./scripts/panel.sh on               switch the debug hook on (relaunches Bridge if it was off)
#   ./scripts/panel.sh permissions      what macOS allows; without these, only post and dump work
#   ./scripts/panel.sh open             open the panel, if it isn't open
#   ./scripts/panel.sh post <command>   any debug hook command: tab:servers, page:newProject, back,
#                                       expand:<repository path>, click:<x>,<y>, … (Panel.swift lists them)
#   ./scripts/panel.sh hover <dx> <dy>  put the pointer at a point counted from the panel's top left corner
#   ./scripts/panel.sh click <dx> <dy>  click there
#   ./scripts/panel.sh shot <file.png> [panel|window]   screenshot of the panel (or the main window)
#   ./scripts/panel.sh dump             what the panel shows, in words
#   ./scripts/panel.sh off              close the panel and switch the debug hook off again
#
# Points, not pixels: a screenshot from a Retina display has two pixels to the point.
set -euo pipefail
cd "$(dirname "$0")/.."

DOMAIN=com.olikab.bridge
TOOL=.build/panel-tool

if [[ ! -x "$TOOL" || scripts/panel-tool.swift -nt "$TOOL" ]]; then
    mkdir -p .build
    swiftc -O scripts/panel-tool.swift -o "$TOOL"
fi

hook_on() { [[ "$(defaults read "$DOMAIN" debugAutomation 2>/dev/null || echo 0)" == 1 ]]; }

# "x y width height" of the first window of that kind, empty when there is none on screen.
frame() { "$TOOL" windows | awk -v kind="$1" '$1 == kind { print $2, $3, $4, $5; exit }'; }

need_frame() {
    local found
    found=$(frame "$1")
    if [[ -z "$found" ]]; then
        echo "Bridge's $1 isn't on screen (the panel closes when another app takes the keyboard: run open again)." >&2
        exit 1
    fi
    echo "$found"
}

permissions() {
    "$TOOL" permissions
    # Only Bridge can tell about its own: the click that opens the panel is posted by Bridge itself.
    rm -f /tmp/bridge-ax.txt
    "$TOOL" post axcount
    for _ in $(seq 20); do [[ -s /tmp/bridge-ax.txt ]] && break; sleep 0.1; done
    case "$(cat /tmp/bridge-ax.txt 2>/dev/null)" in
        *"trusted false"*) echo "Bridge, Accessibility (open, click): NO" ;;
        "") echo "Bridge, Accessibility (open, click): no answer (is the debug hook on?)" ;;
        *) echo "Bridge, Accessibility (open, click): yes" ;;
    esac
}

relaunch() {
    pkill -x Bridge || true
    # Bridge stops its dev servers before it quits; `open` before that would only bring the old copy forward.
    for _ in $(seq 50); do pgrep -x Bridge >/dev/null || break; sleep 0.1; done
    open /Applications/Bridge.app
    sleep 4
}

case "${1:-}" in
    on)
        if hook_on && pgrep -x Bridge >/dev/null; then
            echo "The debug hook is already on."
        else
            defaults write "$DOMAIN" debugAutomation -bool true
            relaunch
            echo "The debug hook is on. Run ./scripts/panel.sh off when done."
        fi
        permissions
        ;;
    permissions) permissions ;;
    open)
        hook_on || { echo "Run ./scripts/panel.sh on first." >&2; exit 1; }
        if [[ -z "$(frame panel)" ]]; then
            # A real click: "toggle" does nothing while another app is in front.
            "$TOOL" post click:status
            for _ in $(seq 20); do [[ -n "$(frame panel)" ]] && break; sleep 0.1; done
            sleep 0.6
        fi
        if [[ -z "$(frame panel)" ]]; then
            echo "The panel didn't open." >&2
            permissions >&2
            exit 1
        fi
        frame panel
        ;;
    post)
        hook_on || { echo "Run ./scripts/panel.sh on first." >&2; exit 1; }
        "$TOOL" post "${2:?a debug hook command}"
        sleep 0.8
        ;;
    hover | click)
        POINT=$(need_frame panel)
        read -r X Y _ _ <<< "$POINT"
        X=$((X + ${2:?dx})) Y=$((Y + ${3:?dy}))
        if [[ "$1" == hover ]]; then "$TOOL" move "$X" "$Y"; else "$TOOL" post "click:$X,$Y"; fi
        # Past the tooltip's 0.45 s, so it's in the picture.
        sleep 0.9
        ;;
    shot)
        OUT="${2:?a file name}"
        RECT=$(need_frame "${3:-panel}")
        read -r X Y W H <<< "$RECT"
        # A region and not the window alone, which loses what's behind the glass, tooltips and popovers.
        screencapture -x -R "$((X - 12)),$Y,$((W + 24)),$((H + 12))" "$OUT"
        echo "$OUT ($W x $H pt; the ${3:-panel}'s top left corner is 12 pt in from the left)"
        ;;
    dump)
        hook_on || { echo "Run ./scripts/panel.sh on first." >&2; exit 1; }
        rm -f /tmp/bridge-debug.txt
        "$TOOL" post dump
        # It asks for the agent's newest version first, over the network.
        for _ in $(seq 100); do [[ -s /tmp/bridge-debug.txt ]] && break; sleep 0.1; done
        cat /tmp/bridge-debug.txt
        ;;
    off)
        if hook_on && [[ -n "$(frame panel)" ]]; then "$TOOL" post click:status; fi
        defaults delete "$DOMAIN" debugAutomation 2>/dev/null || true
        # The running copy keeps listening until it's next launched, which harms nothing and isn't worth
        # stopping the user's dev servers for.
        echo "The debug hook is off from Bridge's next launch."
        ;;
    *)
        sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
        exit 1
        ;;
esac
