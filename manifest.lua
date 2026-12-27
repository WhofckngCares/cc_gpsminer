return {
  version = 13,
  files = { "gpsminer.lua", "minerhub.lua", "chunkkeeper.lua", "fuelcourier.lua", "minerupdate.lua" },
  -- shown on minerhub ([vN] -> update page): what is new in this version
  notes = {
    "Progress web page: the hub can send its data every 2 minutes to the web app in web/ (chunk map, time left, fuel, all turtles). Set up: /minerhub_web.txt, see the README.",
    "If the web app is down, the hub keeps working and shows why sending failed on the update page.",
  },
}
