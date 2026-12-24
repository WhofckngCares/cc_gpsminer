return {
  version = 12,
  files = { "gpsminer.lua", "minerhub.lua", "chunkkeeper.lua", "fuelcourier.lua", "minerupdate.lua" },
  -- shown on minerhub ([vN] -> update page): what is new in this version
  notes = {
    "Fix: the fuel courier keeps its depot chunk (and the central chest's chunk) loaded, also while it waits; it used to stop at the depot when no player was near.",
    "[Forget area] now sticks: other hubs forget the area too, and it does not come back when a turtle or hub sends it again.",
    "Turtles only offer unfinished, not forgotten areas to join.",
  },
}
