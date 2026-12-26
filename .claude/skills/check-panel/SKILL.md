---
name: check-panel
description: Look at a change in the real, installed Bridge before saying it works. Installs the build, opens the menu bar panel, goes to the right tab or page, takes screenshots and goes through hover, open, empty and long-text states. Use after any change to what the panel, its pages, rows, tooltips, animations or the main window show, and whenever the user says something isn't showing, looks wrong, flickers, jumps or stutters ("jeg ser ikke animasjonen", "det vises ikke", "sjekk at det ser bra ut", "det hakker"), even if they don't ask for a check.
---

# Check the panel

The owner has too often been the one to find that a change didn't show, or only looked right in one
state. So look at the installed app yourself, and say only what you saw.

## 1. Install and get ready

```sh
swift test                      # when tested logic was touched
./build.sh --install
./scripts/panel.sh on           # debug hook on, then a list of what macOS allows
```

`on` relaunches Bridge if the hook was off, which stops dev servers started from Bridge.
`build.sh --install` does too. Don't relaunch more often than needed.

If a permission says NO:

- Terminal (Screen Recording, Accessibility): the app this session runs in needs it, usually Rex. The
  Rex server must be restarted before it takes effect, and a session from before that never gets it.
- Bridge (Accessibility): System Settings › Privacy & Security › Accessibility.

Tell the owner which one is missing; don't try to work around it. If the computer-use tools are
available, they have permissions of their own: offer them, as they take over the screen. Otherwise do
what still works (`post`, `dump`, tests) and say plainly that the change hasn't been seen on screen.

## 2. Go there and look

```sh
./scripts/panel.sh open
./scripts/panel.sh post tab:servers              # or tab:repos, page:newProject, page:settings, back
./scripts/panel.sh post "expand:$PWD"            # opens or folds a repository's row
./scripts/panel.sh hover 200 180                 # points from the panel's top left corner
./scripts/panel.sh click 200 180
./scripts/panel.sh shot <scratchpad>/after.png   # add "window" for the main window
./scripts/panel.sh dump                          # what the status line, usage and sessions say, in words
```

Read each screenshot, don't just take it. A Retina screenshot has two pixels to the point, so halve
its coordinates, and take off the 12 pt margin on the left, before using them in `hover` or `click`.
Every hook command is in `PanelState.installDebugHook` (`Sources/Bridge/Panel.swift`); a page without
one gets a `page:` case there.

`click` presses real buttons in the owner's own repositories. Never click commit, push, pull, stop,
remove, discard or Run; look at those with `hover`. The panel closes when another app takes the
keyboard: run `open` again.

## 3. States to go through

Only those the change can affect, but think through each one, as most misses were here:

- At rest, under the pointer, and open. Nothing may move under the pointer, and the row keeps its height.
- With every badge at once and with none; a long repository or branch name; a short one.
- Each session state: working, waiting for you, idle, several at once.
- Empty: no repositories, no servers, no agent installed, a filter with no matches.
- After opening and closing whatever adds rows: no empty space at the bottom, nothing cut off.
- Fields aren't black, and line up with the buttons beside them.
- The main window too, when the change is in a shared piece, or is something the panel can do and the
  window should.
- Light and dark, when a color or material changed. Switching is for the whole Mac, so ask first, or
  say which one you checked.

An animation can't be judged from one screenshot. Take several quickly after the command that starts
it, or record with `screencapture -v`, and look at the frames. For stutter, measure: see "Smoothness"
and "Scale" in `CLAUDE.md` (`xctrace` with "Animation Hitches"), and delete the trace afterwards.

## 4. Finish

```sh
./scripts/panel.sh off
```

Always, also when the check failed. Fix what you found and look again. Then report in a few lines:
which states you saw, what you fixed, and what you couldn't check and why.
