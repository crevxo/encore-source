# Encore

A macro recorder for macOS. Record what you do once, play it back as many
times as you like. It also does plain repetition -- one key or click, sent on
an interval -- without recording anything.

## The two modes

**Repeat** -- pick a key or a mouse button, set how often it fires, and press
the play hotkey. Good for anything that just needs the same input over and
over. Interval, a random amount of variation, and how long each press is held
are all adjustable.

**Record** -- press the record hotkey, do the thing, press it again to stop.
Encore captures keystrokes, clicks and scrolling, and optionally mouse
movement. Play it back at normal speed, faster, or slower, once or on a loop.

Recordings can be saved to a library -- double-click a row to load it, point at
one to delete it.

## Hotkeys

Four of them: record, play, stop, and repeat. They work anywhere, including
in full-screen games, which is the point of having them at all. Click a key in
settings, then press the one you want; Delete clears it, Esc cancels.

## Permissions

Encore needs Accessibility access, because it types and clicks on your behalf
and listens for hotkeys while other apps are in front. The app shows a banner
with an **Allow…** button until the permission is granted, and reports its own
status so you can tell whether macOS actually took it.

## Building it

    cd swift && ./build.sh

Produces `swift/build/Encore.app`. Ad-hoc signed, so the first launch needs a
right-click ▸ Open.

Settings live in `settings.json` and saved macros in `macros/` -- both plain
JSON, editable by hand.
