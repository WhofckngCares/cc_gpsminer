import { useState } from "react";
import { list, hm, short, itemName, FUEL_VALUES, plural } from "./format.js";

function ChunkMap({ area, heights }) {
  const chunks = list(area.chunks);
  if (!chunks.length) return <div className="sub">No chunks known.</div>;
  const xs = chunks.map((c) => c.cx), zs = chunks.map((c) => c.cz);
  const x0 = Math.min(...xs), z0 = Math.min(...zs);
  const nx = Math.max(...xs) - x0 + 1, nz = Math.max(...zs) - z0 + 1;
  const cell = 40, gap = 4;
  const colours = (c) =>
    c.s === "done" ? ["var(--cobalt)", "#fff"] : c.s === "claimed" ? ["var(--amber)", "#111"] : ["var(--line)", "var(--muted)"];
  // at most 64 px per chunk on screen (small areas), north is up
  return (
    <svg viewBox={`0 0 ${nx * cell} ${nz * cell}`} role="img" aria-label={`Chunk map of ${area.name}`}
      style={{ maxWidth: `${nx * 64}px`, margin: "0 auto" }}>
      {chunks.map((c) => {
        const [fill, ink] = colours(c);
        const x = (c.cx - x0) * cell, y = (c.cz - z0) * cell;
        const text = heights
          ? c.layers != null ? String(c.layers) : c.est != null ? `~${c.est}` : ""
          : c.s === "claimed" && c.by ? c.by.replace(/^Miner-/, "").slice(0, 3) : "";
        const depth = c.layers != null ? `, ${c.layers} layers` : c.est != null ? `, ~${c.est} layers (estimate)` : "";
        return (
          <g key={`${c.cx},${c.cz}`}>
            <rect x={x + gap / 2} y={y + gap / 2} width={cell - gap} height={cell - gap} rx={4} fill={fill}>
              <title>{`Chunk ${c.cx},${c.cz}: ${c.s}${c.by ? ` (${c.by})` : ""}${depth}`}</title>
            </rect>
            {text && (
              <text x={x + cell / 2} y={y + cell / 2 + 5} textAnchor="middle" fontSize={14} fontFamily="Inter, sans-serif"
                fontWeight={600} fill={ink}>{text}</text>
            )}
          </g>
        );
      })}
    </svg>
  );
}

export default function Area({ area }) {
  const [heights, setHeights] = useState(false);
  const pct = area.total ? Math.round((area.done / area.total) * 100) : 0;
  const finished = area.total > 0 && area.done >= area.total;
  const eta = area.eta == null ? null
    : area.rel >= 0.2 ? `${hm(area.eta * (1 - area.rel))}–${hm(area.eta * (1 + area.rel))}` : hm(area.eta);
  const lacking = area.fuelNeed != null && area.fuelHave != null && area.fuelHave < area.fuelNeed;
  const value = FUEL_VALUES[area.fuelName];
  const items = (n) => (value ? `~${Math.ceil(n / value)} ${itemName(area.fuelName)}s` : "fuel units");
  const fuelPct = Math.min(100, area.fuelNeed ? (area.fuelHave / area.fuelNeed) * 100 : 100);

  return (
    <section className="area">
      <div className="wrap">
        <div className="area-head">
          <h2>{area.name}</h2>
          <div className="where">{`x ${area.x1}..${area.x2} · z ${area.z1}..${area.z2} · from y ${area.floor}`}</div>
        </div>
        <div className="area-body">
          <div className="map">
            <ChunkMap area={area} heights={heights} />
            <div className="bar">
              <span>{heights ? "Layers per chunk (~ = estimated)" : "Blue: done · amber: being dug · grey: free"}</span>
              <button onClick={() => setHeights(!heights)} aria-pressed={heights}>{heights ? "Show state" : "Show heights"}</button>
            </div>
          </div>
          <div className="figs">
            <div className="fig">
              <div className="label">Chunks done</div>
              <div className="big">{pct}%</div>
              <div className="sub">{`${area.done} of ${area.total}`}</div>
              <div className="meter"><i style={{ width: `${pct}%` }} /></div>
            </div>
            <div className="fig">
              <div className="label">{finished ? "Status" : "Time left"}</div>
              <div className="big">{finished ? "Done" : eta ? `~${eta}` : "?"}</div>
              <div className="sub">
                {finished ? "All chunks are dug" : eta ? `with ${plural(area.workers, "turtle")}`
                  : area.workers ? "known after the first chunk" : "no turtle working"}
              </div>
            </div>
            {!finished && area.fuelNeed != null && (
              <div className="fig wide">
                <div className="label">Fuel still needed</div>
                <div className={`big${lacking ? " warn" : ""}`}>{short(area.fuelNeed)}</div>
                <div className="sub">{`${items(area.fuelNeed)} · have ${short(area.fuelHave)} (chests ${short(area.chestFuel)})`}</div>
                <div className="meter"><i style={{ width: `${fuelPct}%`, background: lacking ? "var(--red)" : "var(--ok)" }} /></div>
              </div>
            )}
            {!finished && area.chestHours != null && (
              <div className="fig wide">
                <div className="label">Fuel chests last</div>
                <div className={`big${area.chestHours < 1 ? " warn" : ""}`}>{area.chestFuel > 0 ? `~${hm(area.chestHours * 3600)}` : "Empty"}</div>
                <div className="sub">{area.chestFuel > 0 ? "at the current use" : "the turtles only have what they carry"}</div>
              </div>
            )}
          </div>
        </div>
      </div>
    </section>
  );
}
