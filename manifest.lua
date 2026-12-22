return {
  version = 11,
  files = { "gpsminer.lua", "minerhub.lua", "chunkkeeper.lua", "fuelcourier.lua", "minerupdate.lua" },
  -- shown on minerhub ([vN] -> update page): what is new in this version
  notes = {
    "Fuel courier: a screen like the mining turtles (status, cargo, next stop, log) with [P]ause, [H]ome and [D]eliver.",
    "Fuel courier: [Find] on its card on the hub.",
    "Fuel courier: when something blocks its way higher than it climbs, it climbs 40 blocks higher, moving back first if something is above it.",
  },
}
