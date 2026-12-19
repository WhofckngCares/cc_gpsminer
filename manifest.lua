return {
  version = 10,
  files = { "gpsminer.lua", "minerhub.lua", "chunkkeeper.lua", "fuelcourier.lua", "minerupdate.lua" },
  -- shown on minerhub ([vN] -> update page): what is new in this version
  notes = {
    "Fix: the hub crashed when saving (\"Cannot serialize table with repeated entries\") after it made cards from the turtles' homes.",
    "The hub saves its data safely: a crash or a full disk while saving no longer empties its data file.",
    "Cards made from a turtle's home show \"not heard from\" and its home with [Find].",
    "Updates no longer fill the hub's disk (\"Out of space\"), and the hub shows these notes (what's new).",
  },
}
