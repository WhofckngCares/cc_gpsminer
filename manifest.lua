return {
  version = 14,
  files = { "gpsminer.lua", "minerhub.lua", "chunkkeeper.lua", "fuelcourier.lua", "minerupdate.lua" },
  -- shown on minerhub ([vN] -> update page): what is new in this version
  notes = {
    "Updates need much less disk space: the old programs are moved into the backup instead of copied. A nearly full hub can update again.",
    "The hub saves its data compact (about half the size).",
  },
}
