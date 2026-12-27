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
- Its screen shows what it does (status, cargo, next stop, a log) with
  **[P]ause / [C]Go on**, **[H]ome** (wait at the depot) and **[D]eliver**
  (keys or clicks). On the hub, its card has **[Find]**.
- It keeps its depot chunk (and the chunk of the central chest) loaded
  through the chunk keeper, also while it waits there.
- If something blocks its way higher than it climbs by itself (24 blocks),
  it climbs `ESCAPE_CLIMB` (40) blocks higher; where something is above it,
  it first moves back (up to 32 blocks) until it can go up. It flies on at
  that height and comes down at the chest. It still never digs.

### Starting after a restart
`minerhub`, `chunkkeeper` and `fuelcourier` add themselves to the startup
(`/startup/<name>.lua`) on their first start; `gpsminer` does it for as long
as it has a job. **If a computer has its own `startup.lua`**, CraftOS
ignores the `/startup` folder: the programs then leave your file alone and
print the line you have to add to it (e.g. `shell.run("minerhub")`).

## Release a new version

1. Commit the changed programs.
2. Raise `version` in `manifest.lua` by one (e.g. `version = 1` → `version = 2`) and commit it.
   `notes` in `manifest.lua` is the "What's new" list the hub shows on its
   update page (before installing, and once afterwards via **[vN: what's new]**);
   replace it with the notes of the new version.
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
back to the version before (it downloads those files from the release on
GitHub again), **blocks** the bad version and brings all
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

A computer has 1 MB of disk space (CC:Tweaked default). During an update
the hub uses about 770 KB, a turtle about 480 KB: the update moves the old
programs into the backup instead of copying them, so only the new files
need room. If there is not enough room, the update stops with "not enough
disk space" and nothing changes; delete files you do not need (old
programs) and try again.

Updating from a version before this change on a nearly full hub
("252 KB free, 290 KB needed"): put the new updater in place by hand once,
then install as usual (the hub has already downloaded the new version):
```
delete /minerupdate.lua
copy /.minerupdate/cache/minerupdate.lua /minerupdate.lua
reboot
```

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
- **Storage chests**: how full they are (percent of their slots) on each
  card ("Chests 63%", orange from 75 %, red from 90 % or when full) and in
  the turtle's settings ([More]). The turtle notes it whenever it unloads.
  **[Recheck chests]** there makes the turtle count its chests again (after
  you added or removed some): when it unloads next, or right away if it
  waits because they are full.

Unloading fills the lowest chest first and tops up stacks that are not
full yet: when the bottom chest is full but holds 27 seeds, new seeds go
onto that stack (up to 64) and only the rest goes into the chest above.
When a storage chest is full, the turtle also **compacts** it: it merges
partial stacks of the same item (left over when items were taken out or
put in by hand) and tries again. With junk dropping on, the turtle throws
its junk away before every trip home, so no junk ends up in the chests.

## Junk list (`junklist.txt`)

`junklist.txt` in the repository is the junk list of **all** turtles: one
item per line (`granite` = `minecraft:granite`, other mods with their full
name), `#` starts a comment. Edit it on GitHub whenever you like; no new
version is needed. minerhub reads it from the branch at every update check
(once an hour, or **[vN] → [Check now]**) and hands it to the turtles; they
keep it across updates. Each turtle can still add its own items (its junk
list on minerhub or `[J]unk` on the turtle); those come on top. An empty
file means no shared junk; without the file every turtle uses its own list
as before. This costs one more GitHub request per check.

## Progress web page (optional)

The hub can send its data to a small web app, which shows the progress in
a browser: chunk map, time left, fuel, every turtle, the courier and the
chunk keeper. The folder `web/` is the app (React with Vite, plus a Node
server without extra packages, in one Docker container).

Mining never depends on it. If the web app is down, slow or refuses the
data, the hub writes the reason on its update page ("Web page: sending
failed: ...") and tries again 2 minutes later; nothing else changes.

1. **Deploy the app** (homeserver with the `site` command):
   ```
   site deploy gpsminer web --port 3000
   ```
   In the app's `.env` on the server (see `web/.env.example`):
   ```
   MINER_KEY=CHOOSE-A-LONG-SECRET
   VIEW_PASSWORD=...        # optional: the page asks for it
   ```
   Your coordinates are on the page, so set `VIEW_PASSWORD` if others can
   reach the address. Use it instead of `--auth`: `--auth` puts a password
   in front of everything, and then the hub's data is refused too. With
   `VIEW_PASSWORD` the hub only needs its key. The newest data is kept in
   `/data/status.json`, so it survives updates of the app.
2. **On the hub** create `/minerhub_web.txt` (`edit minerhub_web.txt`):
   ```
   https://gpsminer.apps.example.de/api/status
   CHOOSE-A-LONG-SECRET
   ```
   (your app address, then the same key as `MINER_KEY`). The hub sends a
   snapshot every 2 minutes; the page loads it every 2 minutes. The update
   page of the hub shows "Web page: sent ... ago" or why it failed. The file
   is kept across updates.
3. **"Domain not permitted" or similar on the hub's update page?**
   CC:Tweaked refuses local addresses (192.168.x.x, 10.x.x.x, localhost).
   If the app's address leads to such an address inside your network,
   allow that one name in `serverconfig/computercraft-server.toml` in the
   world folder, **above** the `host = "$private"` rule, then restart the
   Minecraft server:
   ```
   [[http.rules]]
       host = "gpsminer.apps.example.de"
       action = "allow"
   ```

Run it locally: `cd web`, `npm install`, `npm run build`, then
`MINER_KEY=test DATA_DIR=./data npm start` (port 3000). For working on the
page, `npm run dev` runs Vite and forwards `/api` to port 3000.

## Old areas

On the hub: [Areas] → the area → **[Forget area]** (press twice). The hub
forgets it for good: other hubs forget it too, it is not taken back when a
turtle or hub sends it again, and turtles that join no longer see it.
Turtles only offer unfinished areas to join. If a turtle still mines in a
forgotten area, the area comes back.

## Finding turtles

A turtle whose chunk is no longer loaded stops (it sleeps until a player
comes near, then carries on). The hub keeps every card, also across a
restart:

- **Finished** cards show where the turtle parked (its home), with [Find].
  When a turtle finishes, it keeps its home chunk loaded until a hub has
  confirmed the "Finished" card (at most `DONE_LOADED_SECONDS`, 2 minutes),
  so a hub that is on and in range always gets it.
- **OFFLINE** cards show where the turtle was last heard of, with [Find].
  If its area is finished, the card shows its home instead ("At home?"),
  because finished turtles park there.
- A turtle of an area the hub knows but has no card for (it finished
  while the hub was off) gets a card at its home.

[x] on an offline or finished card removes it for good.

## Fuel

At home a turtle takes the fuel it expects to need along: its part of the
fuel the rest of the area needs (estimate, plus 25 %), at most what fits in
the turtle (20,000; advanced turtle 100,000). Before the first chunk is
finished it takes `REFUEL_TARGET` (8,000). It fills the fuel slot and burns
some of it to make room. From a fuel chest that other turtles share it
takes at most an equal part (`FUEL_FAIR_SHARE`). Fuel in a turtle is not
lost when the area is done: it keeps it for the next job.
