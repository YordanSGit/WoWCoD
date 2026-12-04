# WoWCoD

Call of Duty style hit markers and killstreaks for **World of Warcraft: Forever** (interface 16001). The hit markers from Pulen's Kit 0.7.8 as an addon of their own.

Display only: never casts, targets, moves or uses items.

## What it does
- A white X in the middle of the screen when your damage lands, a red X for a kill, a small grey X for a miss.
- Score popups: +10 a hit, +5 a DoT tick, kill confirmed +100 / elite +500 / boss +1,000, combos (x5, x10, x20), double / triple / multi kills.
- Killstreak rewards with a banner and sound: 3 UAV, 4 Care Package, 5 Predator Missile, 7 Attack Helicopter, 9 Strafe Run, 12 AC-130, 15 Juggernaut, 17 Osprey Gunner, 25 Tactical Nuke. Names only, nothing in the game changes.
- The killstreak resets when you die, and also after a set time from its first kill (setting "Reset the killstreak after": 5 to 120 min, or Never; default 30).
- Session score under the marker in combat; best session saved per character.
- Hit sounds: Crisp, Heavy, Classic, or your own files. Volume sliders for hits and for kills / killstreaks.

Forever gives addons no combat log and hides combat amounts, so hits are pieced together from your casts and `UNIT_COMBAT` on your target, and kills from kill, death and XP events. `/hits status` shows which way it's working.

## Install
Copy this folder into `_forever_\Interface\AddOns\WoWCoD\` (only `WoWCoD.toc`, the `.lua` files and `Media\` are needed) while logged out, then start the game. **A full game restart is needed the first time** (the game only finds new sound and font files after a restart).

If Pulen's Kit is installed, WoWCoD copies its hit marker settings, marker and banner positions and best score on first login (Pulen's Kit's own data is only read). Pulen's Kit keeps its own copy of the hit markers: if both are on, WoWCoD says so at login. Untick "Hit markers and score" in one of them (`/pk` > Hit markers, or `/hits`) so markers don't play twice.

## Your own sounds
Put them in `Media\custom\` (never in this repo):
- `hit.ogg`, `kill.ogg`, `tick.ogg`, `streak.ogg`, picked with the "Hit sound: My own files" setting (a missing one falls back to Crisp).
- `streaks\<reward>.ogg` voice lines: `uav`, `care_package`, `predator_missile`, `attack_helicopter`, `strafe_run`, `ac130`, `juggernaut`, `osprey_gunner`, `nuke` (and `nuke2`, one of the two at random).
- Quieter copies for the volume sliders go in `v10` ... `v90` folders beside each file (same names).
- Converting from mp3: `ffmpeg -i in.mp3 -map 0:a -c:a libvorbis out.ogg` (`-map 0:a` drops cover art, which otherwise stops WoW playing the file).

## Commands
- `/hits` settings (also Esc > Options > AddOns > WoWCoD)
- `/hits status` how hits are detected, your score and best
- `/hits test` hits, a kill and a killstreak; `/hits streaks` every killstreak in turn
- `/hits unlock` / `/hits lock` move the marker and banner; `/hits resetpos`
- `/hits reset` clear this character's best score
- `/hits trace on|off`, `/hits debug`. Errors and the detection trace are kept in `WTF\...\SavedVariables\WoWCoD.lua`.

## Sounds and font
All built-in sounds are original, made by `tools/make_hit_sounds.py` (numpy + ffmpeg). Font: Barlow Condensed (SIL Open Font License, `Media/Fonts/OFL-BarlowCondensed.txt`).
