# Space Yeeter 3000

Switch macOS Spaces instantly, with no sliding animation, on any hotkey you like.

- **Instant.** You land on the Space right away. No swoosh.
- **Any key.** ⌘1, ⌃⌥→, F13, a bare key: if your keyboard can press it, you can bind it.
- **Go to Space N, next, previous, or back** to the Space you just left.
- **Lives in the menu bar** as a small `2/5` badge: the Space you're on, out of how many.
  Scroll over the badge to step through Spaces: down for next, up for previous.
- **Add and remove Spaces from the menu.** Optionally, always keep one empty Space ready at the end.
- **Just one permission: Accessibility.** No Screen Recording.

Requires macOS 14 or later on Apple silicon.

## Install

```sh
./build.sh --install
```

This builds the app and installs it to `/Applications/Space Yeeter 3000.app`, then starts it.

The first time, macOS asks for **Accessibility** permission. The app needs it to see your
hotkeys and to trigger the switch. Allow it, and the hotkeys start working within a couple of
seconds. You don't need to relaunch.

## Set up your hotkeys

Click the badge in the menu bar and choose **Settings…** (⌘,).

- **Add Hotkey**, then press the keys you want. Esc cancels.
- Choose what each hotkey does: **Go to Space N**, **Next Space**, **Previous Space**, or
  **Back to last Space**.
- **Wrap around** makes Next and Previous loop past the first and last Space.
- **Launch at login** starts the app when you log in.

Changes apply straight away. Spaces are counted in Mission Control order, on the display under
your mouse pointer.

A key you bind is used up: the app in front won't receive it. For example, binding ⌘1 means
⌘1 no longer switches browser tabs.

### Config file

Settings are stored as plain text in `~/.config/spaceyeeter/config`. Open it from **Settings… >
Edit Config File…**. Edits you save in an editor are picked up automatically.

```
wrap = true
spare = false          # keep one empty Space ready at the end

cmd-1 = 1
cmd-2 = 2
ctrl-alt-right = next
ctrl-alt-left = prev
f13 = back
ctrl-keycode:105 = 3
```

Join the modifiers `cmd`, `alt`, `ctrl` and `shift` with `-` and put the key last. To use a raw
key code, write `keycode:N` as the key. Saving from the Settings window rewrites this file, which
drops any comments you added yourself.

## Add and remove Spaces

The menu shows a row of your Spaces. The one you're on is highlighted, and a small bar marks
Spaces that have windows.

- Click a Space to go there.
- Click **+** to add a Space at the end.
- Hover a Space and click its **×** to remove it. If it has windows, you're asked first, and macOS
  moves them to a neighbouring Space. Full-screen app Spaces can't be removed this way.

**Keep One Empty Space Ready** (in the menu and in Settings) manages Spaces for you. There's always
one empty Space at the end, and as soon as you use it, a new one appears. Empty Spaces left in the
middle are removed once you've moved away from them. That renumbers the Spaces after them, so hotkeys
for "Space N" may land somewhere else afterwards.

macOS has no API for adding or removing Spaces, so the app briefly opens Mission Control and uses
its own buttons. You'll see Mission Control flash for about half a second each time.

## When something gets in the way

- **macOS takes some shortcuts first:** ⌘Tab, ⌘Space, the screenshot keys, and the Mission
  Control shortcuts (⌃←, ⌃→, ⌃1…) while they're turned on. To use one of those for a Space,
  turn it off in System Settings > Keyboard > Keyboard Shortcuts.
- **"Automatically rearrange Spaces based on most recent use"** (System Settings > Desktop & Dock)
  keeps reordering your Spaces, so the numbers stop matching. Turn it off. The app warns you while
  it's on.
- **Already allowed it, but it still asks for permission?** The Accessibility entry belongs to
  an older build. Click **Reset Permission** in the menu or in Settings, then allow it again.
- **Anything else:** check `~/Library/Logs/SpaceYeeter.log`. It records the permission state,
  every hotkey caught, and whether each switch landed.

To check your setup from a terminal, print the parsed config and the Spaces the app sees:

```sh
"/Applications/Space Yeeter 3000.app/Contents/MacOS/SpaceYeeter" --check
```

## Building

`build.sh` compiles `Sources/*.swift` with `swiftc`, so you need the Xcode command line tools.
No Xcode project is involved. `./build.sh test` builds and runs the tests in `Tests/`.
Domain terms are in [GLOSSARY.md](GLOSSARY.md).

The app is signed with a certificate the script creates once and stores in its own keychain at
`~/Library/Application Support/SpaceYeeter/signing`. Your login keychain isn't touched. Because the
signature stays the same, macOS keeps the Accessibility permission across rebuilds. If you delete
that folder, you'll have to allow the app again.

`./build.sh --install` checks that the newly installed app has permission. If it doesn't, the
script clears the old entry and relaunches the app so macOS asks again.

## How it works

To switch, the app posts a synthetic trackpad swipe to the Dock, with almost no distance and a lot
of speed. The Dock makes the switch itself, so it stays in sync with Mission Control, but there's
nothing left for it to animate. The app reads the current Space and the number of Spaces from
macOS, without changing anything there.

## License

MIT. See [LICENSE](LICENSE).
