# gpsminer – mining turtles for CC: Tweaked

| File | Runs on |
|---|---|
| `gpsminer.lua` | every mining turtle |
| `minerhub.lua` | base computer with a monitor, and/or an advanced pocket computer (wireless or ender modem upgrade) |
| `chunkkeeper.lua` | command computer (optional, keeps chunks loaded) |
| `fuelcourier.lua` | a turtle that brings fuel from a central chest to the miners' fuel chests (optional) |
| `minerupdate.lua` | every computer and turtle (installs and updates the others) |
| `manifest.lua` | GitHub only: the newest version number and the list of files |

## Install on a computer or turtle

Replace `USER/REPO` with this repository.

```
wget https://raw.githubusercontent.com/USER/REPO/main/minerupdate.lua
minerupdate setup USER/REPO
minerupdate install gpsminer       (on a mining turtle)
minerupdate install minerhub       (on the hub computer)
minerupdate install chunkkeeper    (on the command computer)
minerupdate install fuelcourier    (on the fuel courier turtle)
```

The hub and the keeper need a `startup.lua` that starts them, so they come
back after an update, e.g. `shell.run("minerhub")`. If there is no startup
file at all, minerupdate creates a one-time one.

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
then hands the files to the turtles and the keeper over the modem. Each
turtle drives home, unloads, updates, restarts and continues its job.

Several hubs (for example one at the base and one on a pocket computer)
can run at the same time. Pressing [Update] on one of them is enough: it
also updates the other hubs.

Other commands: `minerupdate` (show versions), `minerupdate update`,
`minerupdate rollback` (back to the version before the last update).
