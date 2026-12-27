import { useEffect, useState } from "react";
import Area from "./Area.jsx";
import Turtle, { needsYou } from "./Turtle.jsx";
import { list, hm, ago, plural } from "./format.js";

const REFRESH = 2 * 60 * 1000;      // the hub sends every 2 minutes
const STALE = 6 * 60 * 1000;        // three missed sends

function useStatus() {
  const [data, setData] = useState(null);
  const [error, setError] = useState(null);
  useEffect(() => {
    let alive = true;
    const load = async () => {
      try {
        const r = await fetch("/api/status", { cache: "no-store" });
        if (r.status === 404) throw new Error("No data from the hub yet. Is /minerhub_web.txt on the hub set up?");
        if (!r.ok) throw new Error(`The server answered ${r.status}`);
        const d = await r.json();
        if (alive) { setData(d); setError(null); }
      } catch (e) {
        if (alive) setError(e instanceof TypeError ? "The web app cannot be reached" : e.message);
      }
    };
    load();
    const timer = setInterval(load, REFRESH);
    const onShow = () => document.visibilityState === "visible" && load();
    document.addEventListener("visibilitychange", onShow);
    return () => { alive = false; clearInterval(timer); document.removeEventListener("visibilitychange", onShow); };
  }, []);
  return [data, error];
}

function useNow(every = 15000) {
  const [now, setNow] = useState(Date.now());
  useEffect(() => { const t = setInterval(() => setNow(Date.now()), every); return () => clearInterval(t); }, [every]);
  return now;
}

function Header({ data, error, now }) {
  let meta = error || "Loading the newest data from the hub …", note = null;
  if (data) {
    const age = now - (data.received || data.at);
    meta = `${data.hub?.label || "Hub"}${data.hub?.version ? ` v${data.hub.version}` : ""} · updated ${ago(age)}`;
    if (error) note = error;
    else if (age > STALE) note = "The hub has not sent anything for a while";
  }
  return (
    <header className="strip">
      <div className="wrap">
        <h1>Mining progress</h1>
        <div className="meta">{meta}{note && <> <span className="stale">{note}</span></>}</div>
      </div>
    </header>
  );
}

export default function App() {
  const [data, error] = useStatus();
  const now = useNow();
  const footer = <footer><div className="wrap">Sent by minerhub every 2 minutes; this page checks for new data every 2 minutes.</div></footer>;
  if (!data) {
    return <><Header data={data} error={error} now={now} /><div className="wrap empty">{error || "Loading …"}</div>{footer}</>;
  }

  const areas = list(data.areas);
  const open = areas.filter((a) => a.done < a.total);
  const done = areas.filter((a) => a.total > 0 && a.done >= a.total);
  const turtles = list(data.turtles);
  const problems = turtles.filter(needsYou);
  const order = (t) => (needsYou(t) ? 0 : t.finished ? 3 : t.role === "courier" ? 2 : 1);
  const sorted = [...turtles].sort((a, b) => order(a) - order(b) || String(a.label).localeCompare(String(b.label)));
  const keeper = data.keeper;

  return (
    <>
      <Header data={data} error={error} now={now} />
      {problems.length > 0 && (
        <div className="alerts" role="alert">
          <div className="wrap">
            <b>{problems.length === 1 ? "1 turtle needs you" : `${problems.length} turtles need you`}</b>
            <ul>
              {problems.map((t) => (
                <li key={t.id}>
                  {`${t.label}: ${t.offline ? `offline for ${hm(t.ago)}` : t.stuck ? "no progress" : t.status}`}
                  {t.x != null ? ` at ${t.x} ${t.y} ${t.z}` : ""}
                </li>
              ))}
            </ul>
          </div>
        </div>
      )}
      {open.length ? open.map((a) => <Area key={a.id} area={a} />) : <div className="wrap empty">No area is being mined right now.</div>}
      <div className="people">
        <div className="wrap">
          <h2>Turtles</h2>
          <div className="cards">{sorted.map((t) => <Turtle key={t.id} t={t} />)}</div>
          {keeper && (
            <div className="keeper">
              {keeper.online ? `Chunk keeper: ${keeper.loaded} of ${keeper.max} chunks loaded` : "Chunk keeper: offline"}
            </div>
          )}
          {done.length > 0 && (
            <details className="keeper">
              <summary>{plural(done.length, "finished area")}</summary>
              {done.map((a) => <div key={a.id}>{`${a.name}: ${a.total} chunks, x ${a.x1}..${a.x2}, z ${a.z1}..${a.z2}`}</div>)}
            </details>
          )}
        </div>
      </div>
      {footer}
    </>
  );
}
