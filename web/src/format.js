// CC sends an empty list as {}: accept both
export const list = (v) => (Array.isArray(v) ? v : v && typeof v === "object" ? Object.values(v) : []);

// seconds -> "2h05" / "14m"
export const hm = (s) => {
  if (s == null) return "?";
  s = Math.max(0, Math.round(s));
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60);
  return h > 0 ? `${h}h${String(m).padStart(2, "0")}` : `${m}m`;
};

export const ago = (ms) => {
  const s = Math.round(ms / 1000);
  if (s < 60) return "just now";
  if (s < 3600) return `${Math.floor(s / 60)} min ago`;
  return `${hm(s)} ago`;
};

export const short = (n) =>
  n == null ? "?" : n >= 100000 ? `${Math.round(n / 1000)}k` : n >= 10000 ? `${(n / 1000).toFixed(1)}k` : String(Math.round(n));

export const itemName = (name) => (name || "").replace(/^minecraft:/, "").replace(/_/g, " ");

// fuel units per item, to say "~40 blaze rods"
export const FUEL_VALUES = {
  "minecraft:coal": 80, "minecraft:charcoal": 80, "minecraft:coal_block": 800, "minecraft:lava_bucket": 1000,
  "minecraft:blaze_rod": 120, "minecraft:dried_kelp_block": 200,
};

export const plural = (n, one, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;
