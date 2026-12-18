# cc_gpsminer – mining turtles for CC: Tweaked

Repository: **[WhofckngCares/cc_gpsminer](https://github.com/WhofckngCares/cc_gpsminer)**

| File | Runs on |
|---|---|
| `gpsminer.lua` | every mining turtle |
| `minerhub.lua` | base computer with a monitor, and/or an advanced pocket computer |
| `chunkkeeper.lua` | command computer (optional, keeps chunks loaded) |
| `fuelcourier.lua` | a turtle that brings fuel from a central chest to the miners' fuel chests (optional) |
| `minerupdate.lua` | every computer and turtle (installs and updates the others) |
| `manifest.lua` | GitHub only: the newest version number and the list of files |

## Install on a computer or turtle

```
wget https://raw.githubusercontent.com/WhofckngCares/cc_gpsminer/main/minerupdate.lua
minerupdate setup                  (uses WhofckngCares/cc_gpsminer)
minerupdate install gpsminer       (on a mining turtle)
minerupdate install minerhub       (on a hub computer or pocket computer)
minerupdate install chunkkeeper    (on the command computer)
minerupdate install fuelcourier    (on the fuel courier turtle)
```

Every machine needs a **wireless or ender modem** (ender modem recommended:
unlimited range).

## Setting up each machine

### GPS (needed once)
Four computers with wireless/ender modems, placed high up and not in one
line or plane, each running `gps host X Y Z` with its own coordinates (put
that line into its `startup.lua`). The turtles, the pocket hub and the
courier all need a GPS signal where they work.

### Mining turtle (`gpsminer`)
- A mining turtle with a wireless or ender modem.
- Stand it just **outside** the area, at the height of the lowest layer to
  dig, **facing into** the area.
- A chest directly **behind** it for the mined blocks. More chests can be
  stacked on top of it (it finds new ones by itself).
- Optional: chests **left and right** of it with fuel (blaze rods, coal,
  ...) and torches.
- The space directly above the turtle must stay free (also of water and lava:
  the turtles never seal liquid in a home shaft, so it doesn't wall itself off).
- Put some fuel into it and run `gpsminer`: create a new area (two corner
  coordinates, F3) or join an existing one. More turtles: same setup at
  their own spot along the edge, then **Join** (or [Join area] on the hub).
- While a job runs it continues by itself after a restart. When finished it
  keeps showing on the hub until you press a key on it.

### Hub (`minerhub`)
- A computer with a wireless/ender modem, a monitor next to it is
  recommended (advanced monitor: colours and touch). A speaker is optional.
- Or an **advanced pocket computer** with a wireless/ender modem upgrade (it
  gets a compact layout and the [Find] page that guides you to a turtle).
- Run `minerhub`. Several hubs can run at the same time.

### Chunk keeper (`chunkkeeper`, optional)
- A **command computer** (operators only: `/give @p computercraft:computer_command`)
  with a wireless/ender modem, in the same dimension as the turtles.
- Run `chunkkeeper`. It keeps exactly the chunks loaded that the turtles
  (and the courier) need, so they work when nobody is near.

### Fuel courier (`fuelcourier`, optional)
- A turtle with a wireless/ender modem at its **depot**: the central fuel
  chest (e.g. blaze rods) directly **behind** it, the space above it free.
- The column **above every fuel chest** of the miners must be free up to
  the cruise height: the courier comes down there and drops the fuel in from
  above. It never digs.
- Run `fuelcourier` and enter a cruise height above everything on its way.

### Starting after a restart
`minerhub`, `chunkkeeper` and `fuelcourier` add themselves to the startup
(`/startup/<name>.lua`) on their first start; `gpsminer` does it for as long
as it has a job. **If a computer has its own `startup.lua`**, CraftOS
ignores the `/startup` folder: the programs then leave your file alone and
print the line you have to add to it (e.g. `shell.run("minerhub")`).

## Release a new version

1. Commit the changed programs.
2. Raise `version` in `manifest.lua` by one (e.g. `version = 1` → `version = 2`) and commit it.
3. Create a release on GitHub with the tag `v2` (Releases → Draft a new
   release → Choose a tag → type `v2` → Create new tag → Publish release).

The files are downloaded from the tag, so all files of a version always
belong together. Do step 3 right after step 2: until the tag exists, the hub
reports "is there a release with the tag v2?" and tries again an hour later.

minerhub checks `manifest.lua` once an hour. It then shows **[Update v2]**.
Press it, then **[Install version 2]** twice. The hub updates and restarts,
then hands the files to the other hubs, the turtles, the courier and the
keeper over the modem. Each turtle drives home, unloads, updates, restarts
and continues its job (finished turtles update while they wait).

## When a new version has a bug (rollback)

On the hub: **[vN] → [Roll back all to vM]**, press it twice. The hub goes
back to the version before (it keeps those files, otherwise it downloads
them from the release on GitHub), **blocks** the bad version and brings all
hubs, turtles, the keeper and the courier back to that version. Turtles
drive home first, like for an update, and continue their job.

A blocked version is never installed again, neither by [Check now] nor
by another hub. Fix the bug and release the fix with a **higher** number
(e.g. v3 after a bad v2).

Shortly after an update (2 hours), a program that crashes restarts once;
if it crashes again, it goes back to its previous version by itself, blocks
the new one, and the hub's update page shows which machine did that and
why. This protects against bugs that show up while the program runs; a
file with a syntax error is never installed in the first place.

Commands on any computer: `minerupdate` (show versions), `minerupdate update`,
`minerupdate rollback` (this computer only), `minerupdate blocked`,
`minerupdate unblock N`.

## What the hub shows

- **Time left** for each area (cards, area list, area page). Once a chunk
  is finished, the hub estimates the rest from it: neighbouring chunks are
  usually about as high, so the height of an open chunk comes from the
  finished chunks around it, and the time and fuel per block from all of
  them. While only a few chunks are done it shows a range ("2h40-3h40").
- **Fuel still needed** for the area (also as blaze rods / coal), compared
  with what the turtles carry and the fuel chests hold, and **how long the
  fuel chests last**. Below `FUEL_WARN_HOURS` (1 h) the hub warns and rings.
- **[Heights]** on an area's map: layers per chunk (`~` = estimated).
- A working turtle that makes **no progress** for `STUCK_MINUTES` (10 min)
  turns red ("NO PROGRESS") and the hub rings. While something needs you,
  it rings again every `ALARM_REPEAT_MINUTES` (15 min) — needs a speaker
  next to the hub.
- **[More] → [Fuel]**: trips home by reason (fuel, full, update, called)
  and how much fuel the turtle takes along.

## Fuel

At home a turtle takes the fuel it expects to need along: its part of the
fuel the rest of the area needs (estimate, plus 25 %), at most what fits in
the turtle (20,000; advanced turtle 100,000). Before the first chunk is
finished it takes `REFUEL_TARGET` (8,000). It fills the fuel slot and burns
some of it to make room. From a fuel chest that other turtles share it
takes at most an equal part (`FUEL_FAIR_SHARE`). Fuel in a turtle is not
lost when the area is done: it keeps it for the next job.
