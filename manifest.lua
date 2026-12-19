return {
  version = 9,
  files = { "gpsminer.lua", "minerhub.lua", "chunkkeeper.lua", "fuelcourier.lua", "minerupdate.lua" },
  -- shown on minerhub ([vN] -> update page): what is new in this version
  notes = {
    "Updates no longer fill the hub's disk (\"Out of space\"): only one version is kept, the free space is checked before installing.",
    "What's new: the hub shows these notes on its update page, before and after an update.",
  },
}
