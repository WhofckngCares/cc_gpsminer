import { hm, short } from "./format.js";

export const needsYou = (t) => !t.finished && !t.placeholder && (t.alert || t.stuck || t.offline);

export default function Turtle({ t }) {
  const bad = needsYou(t);
  const state = t.placeholder ? "Not heard from" : t.finished ? "Finished" : t.offline ? `Offline (${hm(t.ago)})` : t.stuck ? "No progress" : null;
  const where = t.x != null ? `${t.x} ${t.y} ${t.z}${t.atHome ? " (home?)" : ""}` : "?";
  const rows = t.role === "courier"
    ? [["Trips", t.trips ?? 0], ["Delivered", `${short(t.delivered ?? 0)} fuel`], ["Fuel", short(t.fuel)], ["At", where]]
    : [
        ["Area", t.area || "-"],
        ["Fuel", t.fuel == null ? "?" : `${short(t.fuel)}${t.fuelLeft != null ? ` · ~${hm(t.fuelLeft)}` : ""}`],
        ["Chests", t.storage == null ? "?" : `${t.storage}% full`],
        ["Mined", short(t.mined)],
        ["At", where],
      ];
  return (
    <div className={`card${bad ? " bad" : ""}${t.finished ? " done" : ""}`}>
      <h3>{t.label}<small>{t.role === "courier" ? "courier" : t.version ? `v${t.version}` : ""}</small></h3>
      <div className={`status ${bad ? "warn" : t.finished ? "good" : ""}`}>{state ? `${state}: ${t.status}` : t.status}</div>
      {rows.map(([k, v]) => (
        <div className="row" key={k}>
          <span>{k}</span>
          <span className={k === "Chests" && t.storage >= 90 ? "warn" : ""}>{String(v)}</span>
        </div>
      ))}
    </div>
  );
}
