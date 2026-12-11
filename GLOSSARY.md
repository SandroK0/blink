# Glossary

Domain terms used in the code and in design discussions. Use these names for modules and seams.

**Space**: one of macOS's virtual desktops, as listed in Mission Control. Identified by a Space id
from the system. _Avoid_: workspace, desktop (when you mean any Space).

**Desktop**: a Space you can add, remove and put windows on. The opposite of a full-screen Space.

**Full-screen Space**: the Space macOS creates for an app in full screen. It counts in Space
numbering but can't be removed from the Space strip.

**Space number**: a Space's 1-based position in Mission Control order, full-screen Spaces included.
What hotkeys (`cmd-3 = 3`), the badge (`2/5`) and the Space strip show. Changes when Spaces are added,
removed or reordered; the Space id doesn't.

**Display under the pointer**: the display whose Spaces the app reads and switches, because that's
where the Dock acts.

**Space snapshot**: the Spaces of the display under the pointer at one moment: their numbers, kinds,
which one is current and, when asked for, whether each has windows. Produced by `Spaces.snapshot`.

**Has windows**: a Space holds at least one normal window (visible, layer 0, at least 60×40).
Unknown (nil) is a separate state from "no", and nothing may treat unknown as empty.

**Spare Space**: the empty Space kept at the end when "Keep One Empty Space Ready" is on.

**Badge**: the `2/5` status item in the menu bar.

**Space strip**: the row of Space tiles in the menu, used to switch to, add and remove Spaces.

**Window switcher**: the ⌥Tab panel listing every window of every regular app, one row per window,
grouped by Space. Bound with the `windows` action.

**Window check**: what Accessibility says about a window: a real window (and whether it's
minimized), not a window (a panel, a toolbar strip, a popup), or not found (the app doesn't answer
for windows on other Spaces). Decides whether the window switcher lists it.
