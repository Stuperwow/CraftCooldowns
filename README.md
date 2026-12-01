# CraftCooldowns

A World of Warcraft Forever addon that tracks long crafting cooldowns (Mooncloth, transmutes, the Salt Shaker, and Forever's new ones) for **every character on your account**. It pops up a reminder when one is ready, whichever character you're on.

## How it knows

Forever changed several cooldown lengths, so nothing is hard-coded. Cooldowns are read straight from the game:
- when you craft something that starts a long cooldown,
- when you open a profession window (every recipe with a cooldown),
- when you use an item with a long cooldown, like the Salt Shaker,
- and at login, for anything that character has tracked before.

Each cooldown is saved with its exact ready time, so a crafter's timers keep counting even if you don't log into them for weeks. Transmutes share one cooldown, so they show as a single **Transmute** entry. Cooldowns shorter than 3 hours (like the 1-hour Iron to Gold) are skipped; change that with `/ccd min`.

**First-time setup:** log into each crafter once and open their profession window. After that it tracks itself.

## Reminders

- **At login**: a pop-up lists every cooldown that's ready on any character, e.g. "Mooncloth on Phlin Debt".
- **While playing**: when a cooldown comes up on any character, you get a pop-up and a line in chat within 30 seconds.
- **The reminder keeps coming back at every login until you actually do the craft.** It only stops once a new cooldown starts.
- **OK** hides it until your next login. **Remind me in 1 hour** brings it back in an hour.
- The buttons ignore clicks for the first second and a half, so a stray click while you're logging in can't dismiss it before you see it.
- Ready cooldowns are also listed in chat at every login.

## The overview

Type `/ccd` to see every character and their cooldowns: time left (or **Ready!**), when it'll be ready, and when you last saw that character. Use the X to stop tracking a cooldown or forget a character.

## Commands

| Command | What it does |
|---|---|
| `/ccd` | Open the overview |
| `/ccd list` | Print all cooldowns in chat |
| `/ccd popup` | Turn the pop-ups on or off (chat lines stay) |
| `/ccd sound` | Turn the sound on or off |
| `/ccd test` | Show a sample pop-up |
| `/ccd min <hours>` | Shortest cooldown worth tracking (default 3) |

## Install

Copy the `CraftCooldowns` folder into `World of Warcraft\_forever_\Interface\AddOns\`, then fully restart the game.
