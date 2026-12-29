import { changeText, connFailure } from "../errors";
import { memo, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type RefObject } from "react";
import { ArrowRight, ChevronRight, Layers, Pause, Play, Radio, Sparkles, Split, X } from "lucide-react";
import { collapseRequests, matchQuery, parseQuery } from "../requests";
import { api, type Request } from "../api";
import { askRules, useApp } from "../state";
import { chain, type T, useT } from "../i18n";
import { age, bytes, isIP, processRuleName, siteOf, speed } from "../format";
import { Empty, PageHeader, PageLoad, Segmented, usePoll, useToast } from "../components/ui";
import { ActiveFilters, count, FilterChips, FilterPopover, FilterSection, FilterSummary, SearchToggle, useDebounced, useStored } from "../components/filters";
import { RouteDialog } from "../components/RouteDialog";
import { askAssistant } from "../components/Assistant";
import { RouteControl, useRouteChoices, type RouteSeg } from "./Apps";

// A stable pastel per app name, so the same app is easy to spot in the list.
function hue(s: string) {
  let h = 0;
  for (const c of s) h = (h * 31 + c.charCodeAt(0)) % 360;
  return h;
}

function AppBadge({ app, size = 20 }: { app?: string; size?: number }) {
  if (!app) return <span className="shrink-0 rounded bg-fg/[0.07]" style={{ width: size, height: size }} />;
  return (
    <span
      className="flex shrink-0 items-center justify-center rounded text-[10px] font-bold text-white"
      style={{ width: size, height: size, background: `hsl(${hue(app)} 22% 46%)` }}
    >
      {app[0].toUpperCase()}
    </span>
  );
}

// layerText names where the matched rule comes from (an override, a
// module, a sub-rule table, a temporary rule); nothing for your own rules.
function layerText(layer: string | undefined, t: T): string | undefined {
  if (!layer) return undefined;
  if (layer.startsWith("override:")) return t("layer.override", { name: layer.slice("override:".length) });
  if (layer.startsWith("module:")) return t("layer.module", { name: layer.slice("module:".length) });
  if (layer.startsWith("sub_rules:")) return t("layer.subRules", { name: layer.slice("sub_rules:".length) });
  return t("layer.temporary");
}

function LayerTag({ layer, t }: { layer?: string; t: T }) {
  const text = layerText(layer, t);
  if (!text) return null;
  return (
    <span className="inline-flex min-w-0 max-w-[12rem] items-center rounded border border-line px-1 py-px text-[10px] font-medium leading-none text-muted" title={text} data-layer={layer}>
      <span className="truncate">{text}</span>
    </span>
  );
}

function clock(iso: string) {
  return new Date(iso).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", second: "2-digit", hour12: false });
}

function duration(r: Request) {
  const end = r.end ? new Date(r.end).getTime() : Date.now();
  const s = Math.max(0, (end - new Date(r.start).getTime()) / 1000);
  if (s < 1) return `${Math.round(s * 1000)} ms`;
  if (s < 60) return `${s.toFixed(s < 10 ? 1 : 0)} s`;
  if (s < 3600) return `${Math.floor(s / 60)} min ${Math.floor(s % 60)} s`;
  return `${Math.floor(s / 3600)} h ${Math.floor((s % 3600) / 60)} min`;
}

const recent = () => api.requests({ limit: 1000 });
const STATES = ["all", "active", "closed", "failed"];
const STATE_LABEL = { active: "req.active", closed: "req.closed", failed: "req.failed" } as const;
const stateOf = (r: Request): "active" | "closed" | "failed" => (r.error ? "failed" : r.active ? "active" : "closed");
const lineOf = (r: Request) => r.chain[r.chain.length - 1] ?? "";
// Every row is this high, so the list knows which rows are in view without
// drawing the others.
const ROW = 53;
const SPARE = 10; // rows drawn above and below those in view, for scrolling

export default function Requests() {
  const { status } = useApp();
  const { t } = useT();
  const toast = useToast();
  const running = !!status?.running;
  // The history outlives the core, so it is shown even when Linker is off.
  // Paused, the list stays as it is (no new rows, nothing moves) until
  // resumed; repeats next to each other fold into one row with ×N.
  const [paused, setPaused] = useState(false);
  const [fold, setFold] = useStored("linker.req.fold", "on", (v) => v === "on" || v === "off");
  // Connections lists each request; By app sums them per app with live
  // speeds, fastest first, and a click opens that app's connections.
  const [view, setView] = useStored("linker.req.view", "list", (v) => v === "list" || v === "apps");
  const [appSort, setAppSort] = useStored("linker.req.appSort", "speed", (v) => v === "speed" || v === "total");
  const { data, error, reload } = usePoll(recent, 1500, paused);
  // Search and filters, remembered on this device. State is always shown;
  // app, line and rule are in the Filters popover.
  const [q, setQ] = useStored("linker.req.q", "");
  const qd = useDebounced(q);
  const [state, setState] = useStored("linker.req.state", "all", (v) => STATES.includes(v));
  const [app, storeApp] = useStored("linker.req.app", "all");
  const [line, setLine] = useStored("linker.req.line", "all");
  const [rule, setRule] = useStored("linker.req.rule", "all");
  // An app opened from By app shows its connections; without the app filter
  // again, however it was cleared, the page goes back to By app.
  const [fromApps, setFromApps] = useStored("linker.req.fromApps", "off", (v) => v === "on" || v === "off");
  const chooseView = (v: string) => (setFromApps("off"), setView(v));
  const openApp = (a: string) => (storeApp(a), setView("list"), setFromApps("on"));
  const setApp = (a: string) => {
    storeApp(a);
    if (a === "all" && fromApps === "on") chooseView("apps");
  };
  const [sel, setSel] = useState<string>();
  const [routeFirst, setRouteFirst] = useState(false);
  const [routing, setRouting] = useState<Request>();

  const all = useMemo(() => data?.requests ?? [], [data]);
  // Every word must match; -word must not; "a phrase" is one word.
  const terms = useMemo(() => parseQuery(qd), [qd]);
  const needle = terms.length > 0;
  const bySearch = useMemo(() => (needle ? all.filter((r) => matchQuery(terms, r)) : all), [all, terms, needle]);
  const keep = (r: Request, skip: string) =>
    (skip === "state" || state === "all" || stateOf(r) === state) &&
    (skip === "app" || app === "all" || (r.app ?? "") === app) &&
    (skip === "line" || line === "all" || lineOf(r) === line) &&
    (skip === "rule" || rule === "all" || r.rule === rule);
  // Each filter counts what the others leave; choices are listed by count.
  const facet = (skip: string, key: (r: Request) => string) => {
    const c = count(
      bySearch.filter((r) => keep(r, skip)),
      key,
    );
    return [...c.entries()].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]));
  };
  const stateCounts = new Map(facet("state", stateOf));
  const apps = facet("app", (r) => r.app ?? "");
  const lines = facet("line", lineOf);
  const rules = facet("rule", (r) => r.rule);
  const matched = useMemo(() => bySearch.filter((r) => keep(r, "")), [bySearch, state, app, line, rule]); // eslint-disable-line react-hooks/exhaustive-deps
  const rows = useMemo(() => (fold === "on" ? collapseRequests(matched) : matched), [matched, fold]);
  const lineName = (n: string) => (n === "DIRECT" ? t("req.viaDirect") : n === "REJECT" ? t("sites.r.reject") : n || "—");
  const active = [
    app !== "all" && { key: "app", label: app || t("req.unknownApp"), clear: () => setApp("all") },
    line !== "all" && { key: "line", label: lineName(line), clear: () => setLine("all") },
    rule !== "all" && { key: "rule", label: rule, clear: () => setRule("all") },
  ].filter(Boolean) as { key: string; label: string; clear: () => void }[];
  const clear = () => (setQ(""), setState("all"), setApp("all"), setLine("all"), setRule("all"));
  const selected = all.find((r) => r.id === sel);
  // Clicking a row shows its details; its "Route…" button opens them at
  // "From now on, send this site via…".
  const scroller = useRef<HTMLDivElement>(null);
  const pick = useRef((id: string, route: boolean) => {
    setRouteFirst(route);
    setSel((cur) => (cur === id && !route ? undefined : id));
  }).current;

  // Esc closes the detail panel.
  useEffect(() => {
    if (!sel) return;
    const esc = (e: KeyboardEvent) => e.key === "Escape" && setSel(undefined);
    document.addEventListener("keydown", esc);
    return () => document.removeEventListener("keydown", esc);
  }, [sel]);

  const close = async (id?: string) => {
    try {
      toast.ok(changeText(await api.closeConnection(id), t));
      reload();
    } catch (e) {
      toast.fail(e);
    }
  };
  const anyActive = all.some((r) => r.active);

  return (
    <>
      <PageHeader title={t("req.title")} subtitle={t("req.subtitle")}>
        <Segmented
          compact
          value={view as "list" | "apps"}
          onChange={chooseView}
          options={[
            { value: "list", label: t("req.viewList") },
            { value: "apps", label: t("req.viewApps") },
          ]}
        />
        {view === "list" && <button
          className={`btn-ghost whitespace-nowrap ${fold === "on" ? "text-accent-ink" : ""}`}
          aria-pressed={fold === "on"}
          title={t("req.foldHint")}
          onClick={() => setFold(fold === "on" ? "off" : "on")}
          data-testid="req-fold"
        >
          <Layers size={14} /> {t("req.fold")}
        </button>}
        <button className="btn-ghost whitespace-nowrap" aria-pressed={paused} onClick={() => setPaused(!paused)} data-testid="req-pause">
          {paused ? <Play size={14} /> : <Pause size={14} />} {paused ? t("req.resume") : t("req.pause")}
        </button>
        <button className="btn-ghost whitespace-nowrap" disabled={!running || !anyActive} onClick={() => close()}>
          {t("req.closeAll")}
        </button>
      </PageHeader>
      <div className="shrink-0 space-y-2 px-10 pb-4" data-filters>
        <div className="flex items-center gap-2">
          <FilterChips
            fit
            max={3}
            label={t("req.fState")}
            value={state}
            onChange={setState}
            options={STATES.slice(1).map((k) => ({ key: k, label: t(STATE_LABEL[k as keyof typeof STATE_LABEL]), count: stateCounts.get(k) ?? 0 }))}
          />
          <SearchToggle hotkey value={q} onChange={setQ} placeholder={t("req.filter")} />
          <FilterPopover count={active.length}>
            <FilterSection label={t("req.fApp")}>
              <FilterChips compact label={t("req.fApp")} value={app} onChange={setApp} options={apps.map(([k, n]) => ({ key: k, label: k || t("req.unknownApp"), count: n }))} />
            </FilterSection>
            <FilterSection label={t("req.fLine")}>
              <FilterChips compact label={t("req.fLine")} value={line} onChange={setLine} options={lines.map(([k, n]) => ({ key: k, label: lineName(k), count: n }))} />
            </FilterSection>
            <FilterSection label={t("req.fRule")}>
              <FilterChips
                compact
                label={t("req.fRule")}
                value={rule}
                onChange={setRule}
                max={6}
                options={rules.map(([k, n]) => ({ key: k, label: <span className="truncate font-mono text-[11.5px]">{k || "—"}</span>, title: k, count: n }))}
              />
            </FilterSection>
          </FilterPopover>
        </div>
        <ActiveFilters items={active} />
        <FilterSummary active={state !== "all" || active.length > 0 || needle} onClear={clear} text={t("req.shown", { n: matched.length, total: all.length })} />
        {paused && (
          <div className="text-[12px] text-muted" role="status" data-testid="req-paused">
            {t("req.pausedNote")}
          </div>
        )}
      </div>
      <div className="relative flex min-h-0 flex-1 gap-4 px-10 pb-10">
        <div ref={scroller} className="min-w-0 flex-1 overflow-y-auto overflow-x-hidden [overflow-anchor:none]">
          {!data ? (
            <PageLoad error={error} onRetry={reload} />
          ) : view === "apps" && matched.length > 0 ? (
            <AppList rows={matched} sort={appSort as "speed" | "total"} onSort={setAppSort} onPick={openApp} />
          ) : rows.length === 0 ? (
            <Empty icon={<Radio size={28} />} title={all.length ? t("req.noMatch") : t("req.empty")}>
              {all.length ? t("req.noMatchHint") : running ? t("req.emptyOn") : t("req.emptyOff")}
            </Empty>
          ) : (
            <RowList rows={rows} sel={sel} onPick={pick} scroller={scroller} />
          )}
        </div>
        {selected && (
          <Detail
            r={selected}
            routeFirst={routeFirst}
            running={running}
            onClose={() => setSel(undefined)}
            onDisconnect={() => close(selected.id)}
            onMore={() => setRouting(selected)}
          />
        )}
      </div>
      {routing && <RouteDialog conn={routing} onClose={() => setRouting(undefined)} onDone={() => (setRouting(undefined), reload())} />}
    </>
  );
}

// RowList draws only the rows in view, and a few around them. With requests
// coming in, the 1000 rows all move down at every poll: drawing them all
// kept a CPU busy and made the web view's memory grow for hours. Scrolled
// down, or with the keyboard on a row, the rows being read stay where they are.
function RowList({ rows, sel, onPick, scroller }: { rows: Request[]; sel?: string; onPick: (id: string, route: boolean) => void; scroller: RefObject<HTMLDivElement> }) {
  const [from, setFrom] = useState(0);
  const [fit, setFit] = useState(20); // rows the window has room for
  const [shown, setShown] = useState(rows);
  const seen = useRef<Request[]>([]); // the rows in view, top first
  const now = useRef(rows);
  now.current = rows;
  const moved = useRef(0); // rows that came in above those being read
  if (shown !== rows) {
    // Being read: scrolled down, or a row has the keyboard's focus. Those
    // rows must not leave the page while it is drawn anew, or the focus
    // would be lost.
    const el = scroller.current;
    const focus = el?.querySelector<HTMLElement>("[data-request] :focus-visible")?.closest<HTMLElement>("[data-request]")?.dataset.request;
    if (el && (el.scrollTop > 0 || focus)) {
      const at = new Map(rows.map((r, i) => [r.id, i]));
      // One that is gone, or folded into a newer one: go by the next.
      const id = [focus, ...seen.current.map((r) => r.id)].find((x) => x !== undefined && at.has(x));
      if (id !== undefined) {
        const by = at.get(id)! - shown.findIndex((r) => r.id === id);
        moved.current += by;
        setFrom(Math.max(0, from + by));
      }
    }
    setShown(rows);
  }
  const look = useCallback(() => {
    const el = scroller.current;
    if (!el) return;
    const top = Math.floor(el.scrollTop / ROW);
    const n = Math.ceil(el.clientHeight / ROW) + 1;
    seen.current = now.current.slice(top, top + n);
    setFit(n);
    setFrom(Math.max(0, top - (top % 5) - SPARE)); // in steps: not every pixel scrolled draws anew
  }, [scroller]);
  useLayoutEffect(() => {
    if (scroller.current && moved.current) scroller.current.scrollTop += moved.current * ROW;
    moved.current = 0;
    look();
  }, [rows, look, scroller]);
  useEffect(() => {
    const el = scroller.current;
    if (!el) return;
    el.addEventListener("scroll", look, { passive: true });
    const size = new ResizeObserver(look);
    size.observe(el);
    return () => {
      el.removeEventListener("scroll", look);
      size.disconnect();
    };
  }, [look, scroller]);
  const start = Math.min(from, Math.max(0, rows.length - fit));
  return (
    <div className="card overflow-hidden" role="list">
      <div style={{ height: rows.length * ROW, paddingTop: start * ROW }}>
        {rows.slice(start, start + fit + 5 + 2 * SPARE).map((r, i) => (
          <Row key={r.id} r={r} selected={r.id === sel} onPick={onPick} at={start + i + 1} of={rows.length} />
        ))}
      </div>
    </div>
  );
}

// Row is redrawn only when its request changed (bytes, state) or the
// selection did: the list is polled every 1.5 seconds.
const Row = memo(
  function Row({ r, selected, onPick, at, of }: { r: Request; selected: boolean; onPick: (id: string, route: boolean) => void; at: number; of: number }) {
    const { t } = useT();
    const last = lineOf(r);
    return (
      <div
        role="listitem"
        aria-posinset={at}
        aria-setsize={of}
        aria-current={selected || undefined}
        data-request={r.id}
        style={{ height: ROW }}
        className={`group flex w-full items-center overflow-hidden border-b border-line/60 last:border-0 ${selected ? "bg-accent/[0.08]" : "hover:bg-fg/[0.02]"}`}
      >
        <button onClick={() => onPick(r.id, false)} className="flex min-w-0 flex-1 items-center gap-3 py-2 ps-4 text-start">
          <AppBadge app={r.app} />
          <div className="min-w-0 flex-1">
            <div className="flex items-center gap-2">
              <span dir="auto" className="truncate text-[13px] font-medium">{r.host || r.dest_ip}</span>
              {(r.count ?? 0) > 1 && (
                <span className="shrink-0 rounded bg-fg/[0.07] px-1 font-mono text-[10.5px] tabular-nums text-muted" title={t("req.repeats", { n: r.count ?? 0 })} data-testid="req-count">
                  ×{r.count}
                </span>
              )}
              {r.active && <span className="h-1.5 w-1.5 shrink-0 rounded-full bg-good" title={t("req.active")} />}
              {r.active && ((r.up_bps ?? 0) > 0 || (r.down_bps ?? 0) > 0) && <LiveSpeed up={r.up_bps ?? 0} down={r.down_bps ?? 0} />}
              {r.error && (
                <span className="shrink-0 rounded bg-bad/15 px-1 text-[10.5px] text-bad" title={connFailure(r, t)?.text}>
                  {t("req.failed")}
                </span>
              )}
            </div>
            <div className="flex min-w-0 items-center gap-1.5 text-[11px] text-muted">
              <span dir="auto" className="truncate">{r.app || t("req.unknownApp")}</span>
              <span>·</span>
              <span
                title={last}
                dir="auto"
                className={`max-w-[45%] shrink-0 truncate rounded px-1 ${last === "DIRECT" ? "bg-fg/[0.07]" : last === "REJECT" ? "bg-bad/15 text-bad" : "bg-accent/15 text-accent-ink"}`}
              >
                {last || "—"}
              </span>
              <LayerTag layer={r.layer} t={t} />
              <span className="truncate font-mono">{r.rule}</span>
            </div>
          </div>
          <div className="shrink-0 pe-2 text-end font-mono text-[11px] tabular-nums text-muted">
            <div>{bytes(r.upload + r.download)}</div>
            <div>{r.active ? age(r.start) : clock(r.start)}</div>
          </div>
        </button>
        <div className="w-24 shrink-0 pe-3 text-end">
          {!isIP(r.host) && (
            <button
              className="btn-ghost h-7 px-2 text-[12px] opacity-0 focus:opacity-100 group-hover:opacity-100"
              onClick={() => onPick(r.id, true)}
              title={t("req.siteFrom", { site: siteOf(r.host) })}
            >
              <Split size={12} /> {t("req.routeSite")}
            </button>
          )}
        </div>
      </div>
    );
  },
  (a, b) =>
    a.selected === b.selected &&
    a.onPick === b.onPick &&
    a.at === b.at &&
    a.of === b.of &&
    a.r.id === b.r.id &&
    a.r.count === b.r.count &&
    a.r.active === b.r.active &&
    a.r.upload === b.r.upload &&
    a.r.download === b.r.download &&
    a.r.error === b.r.error &&
    a.r.error_code === b.r.error_code &&
    a.r.layer === b.r.layer &&
    // Times shown move on while it is open.
    !a.r.active,
);

function Detail({
  r,
  routeFirst,
  running,
  onClose,
  onDisconnect,
  onMore,
}: {
  r: Request;
  routeFirst: boolean;
  running: boolean;
  onClose: () => void;
  onDisconnect: () => void;
  onMore: () => void;
}) {
  const { t, lang } = useT();
  const toast = useToast();
  const { countries, lines, groups } = useRouteChoices();
  const site = siteOf(r.host);
  const { data: sites, reload } = usePoll(api.sites, 8000);
  const route = sites?.sites.find((s) => s.domain === site)?.route ?? "off";
  const [busy, setBusy] = useState(false);
  const change = async (via: string) => {
    if (via === route || busy) return;
    setBusy(true);
    try {
      toast.ok(changeText(await api.routeSite({ domain: site, via }), t));
      reload();
    } catch (e) {
      toast.fail(e);
    } finally {
      setBusy(false);
    }
  };
  const seg = (value: string, label: string): RouteSeg => ({ value, label });
  // Opened from a row's "Route…": go straight to the choice.
  const routeRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!routeFirst || !routeRef.current) return;
    routeRef.current.scrollIntoView({ block: "nearest" });
    routeRef.current.querySelector<HTMLElement>("button:not([disabled]), select")?.focus();
  }, [routeFirst, r.id]);
  const fail = connFailure(r, t);
  const field = (label: string, value: React.ReactNode) => (
    <div className="flex gap-3 py-1.5 text-[12px]">
      <div className="w-20 shrink-0 text-muted">{label}</div>
      <div className="selectable min-w-0 flex-1 break-words">{value}</div>
    </div>
  );
  return (
    <aside
      aria-label={t("req.details")}
      className="card w-[360px] shrink-0 overflow-y-auto p-4 max-[1000px]:absolute max-[1000px]:bottom-10 max-[1000px]:end-10 max-[1000px]:top-0 max-[1000px]:z-10 max-[1000px]:floating"
    >
      <div className="flex items-start gap-2.5">
        <AppBadge app={r.app} size={28} />
        <div className="min-w-0 flex-1">
          <div className="selectable break-all text-[14px] font-semibold">{r.host || r.dest_ip}</div>
          <div className="truncate text-[12px] text-muted" title={r.process}>
            {r.app || t("req.unknownApp")}
          </div>
        </div>
        <button className="btn-icon" aria-label={t("req.closeDetails")} title={t("req.closeDetails")} onClick={onClose}>
          <X size={14} />
        </button>
      </div>

      <div className="mt-3 flex flex-wrap items-center gap-1">
        {r.chain.map((n, i) => (
          <span key={i} className="flex items-center gap-1">
            {i > 0 && <ArrowRight size={10} className="text-muted" />}
            <span
              className={`rounded px-1.5 py-px text-[12px] ${i === r.chain.length - 1 ? (n === "DIRECT" ? "bg-fg/[0.07]" : "bg-accent/15 font-medium text-accent-ink") : "text-muted"}`}
            >
              {n}
            </span>
          </span>
        ))}
      </div>

      {!isIP(r.host) && (
        <div className="mt-4 rounded-lg" ref={routeRef} data-route-site>
          <div className="text-[13px] font-medium">{t("req.siteFrom", { site })}</div>
          <div className="mb-2 mt-0.5 text-[11px] text-muted">{t("req.siteHint")}</div>
          {/* Your apps' rules go before your sites' (docs/api.md); a module's or a temporary one is tagged below. */}
          {!r.layer && r.rule.startsWith("PROCESS-") && (
            <div className="mb-2 text-[11px] text-warn" data-app-first>
              {t("route.appFirst", { app: r.app || t("req.unknownApp") })}
            </div>
          )}
          <RouteControl
            route={route}
            countries={countries}
            lines={lines}
            groups={groups}
            onChange={change}
            before={[seg("off", t("sites.r.off")), seg("proxy", t("apps.follow")), { ...seg("auto", t("apps.fastest")), disabled: countries.length === 0 }]}
            after={[seg("direct", t("apps.direct"))]}
            extras={[{ value: "reject", label: t("sites.r.rejectLong") }]}
            wrap
          />
        </div>
      )}
      <div className="mt-3 divide-y divide-line/60 border-y border-line/60">
        {field(
          t("req.rule"),
          <span className="inline-flex flex-wrap items-center gap-1.5">
            <span className="font-mono">{r.rule}</span>
            <LayerTag layer={r.layer} t={t} />
            <button
              className="rounded text-[12px] text-accent2 hover:underline"
              onClick={() => askRules({ host: r.host || r.dest_ip || "", app: processRuleName(r.process), port: Number(r.dest_port) || undefined, ip: r.dest_ip })}
              data-why
            >
              {t("req.why")}
            </button>
          </span>,
        )}
        {field(t("req.state"), r.active ? t("req.openFor", { d: duration(r) }) : t("req.closedAfter", { d: duration(r) }))}
        {field(t("req.started"), clock(r.start))}
        {r.end && field(t("req.ended"), clock(r.end))}
        {field(
          t("req.traffic"),
          <span className="font-mono tabular-nums">
            ↑ {bytes(r.upload)} · ↓ {bytes(r.download)}
          </span>,
        )}
        {field(
          t("req.target"),
          <span className="font-mono">
            {[r.dest_ip, r.dest_port].filter(Boolean).join(":") || "—"} · {r.network}
          </span>,
        )}
        {r.inbound && field(t("req.inbound"), <span className="font-mono">{r.inbound}</span>)}
        {r.process && field(t("req.process"), <span className="font-mono text-[11px]">{r.process}</span>)}
        {fail &&
          field(
            t("req.error"),
            <span className="text-bad" title={fail.raw} data-error-code={r.error_code}>
              {fail.node ? `${fail.node} · ${fail.text}` : fail.text}
            </span>,
          )}
      </div>

      <div className="mt-4 flex flex-wrap gap-2">
        <button className="btn-ghost" onClick={onMore}>
          <Split size={13} />
          {t("route.title")}
        </button>
        <button
          className="btn-ghost"
          onClick={() =>
            askAssistant(t("asst.askRequest", { app: r.app || r.process || t("req.unknownApp"), host: r.host || r.dest_ip || "—", rule: r.rule || "—", route: chain(lang, r.chain) || "—" }))
          }
        >
          <Sparkles size={13} />
          {t("asst.ask")}
        </button>
        {r.active && running && (
          <button className="btn-ghost" onClick={onDisconnect}>
            <X size={13} />
            {t("req.close")}
          </button>
        )}
      </div>
    </aside>
  );
}

// LiveSpeed is an open connection's current upload and download speed.
function LiveSpeed({ up, down }: { up: number; down: number }) {
  const { t } = useT();
  return (
    <span className="shrink-0 font-mono text-[10.5px] tabular-nums text-muted" title={t("req.speedNow")} data-testid="req-speed">
      ↑{speed(up)} ↓{speed(down)}
    </span>
  );
}

type AppRow = { app: string; active: number; requests: number; up: number; down: number; upBps: number; downBps: number };

// AppList sums the requests the filters leave by app: open connections,
// live speed (the open ones' speeds added up) and bytes. Sorted by speed
// (then open connections, then bytes) or by bytes.
function AppList({ rows, sort, onSort, onPick }: { rows: Request[]; sort: "speed" | "total"; onSort: (v: "speed" | "total") => void; onPick: (app: string) => void }) {
  const { t } = useT();
  const apps = useMemo(() => {
    const by = new Map<string, AppRow>();
    for (const r of rows) {
      const k = r.app ?? "";
      let a = by.get(k);
      if (!a) by.set(k, (a = { app: k, active: 0, requests: 0, up: 0, down: 0, upBps: 0, downBps: 0 }));
      a.requests++;
      a.up += r.upload;
      a.down += r.download;
      if (r.active) {
        a.active++;
        a.upBps += r.up_bps ?? 0;
        a.downBps += r.down_bps ?? 0;
      }
    }
    const total = (a: AppRow) => a.up + a.down;
    const now = (a: AppRow) => a.upBps + a.downBps;
    return [...by.values()].sort((a, b) =>
      sort === "total" ? total(b) - total(a) || now(b) - now(a) : now(b) - now(a) || b.active - a.active || total(b) - total(a),
    );
  }, [rows, sort]);
  return (
    <div className="space-y-2" data-testid="req-apps">
      <div className="flex items-center justify-between gap-3 text-[12px] text-muted">
        <span>{t("req.appsNote")}</span>
        <Segmented
          compact
          value={sort}
          onChange={onSort}
          options={[
            { value: "speed", label: t("req.sortSpeed") },
            { value: "total", label: t("req.sortTotal") },
          ]}
        />
      </div>
      <div className="card overflow-hidden" role="list">
        {apps.map((a) => (
          <button
            key={a.app}
            role="listitem"
            onClick={() => onPick(a.app)}
            title={t("req.appOpenList", { app: a.app || t("req.unknownApp") })}
            className="flex w-full items-center gap-3 border-b border-line/60 py-2.5 ps-4 pe-4 text-start last:border-0 hover:bg-fg/[0.02]"
            data-req-app={a.app}
          >
            <AppBadge app={a.app} />
            <div className="min-w-0 flex-1">
              <div dir="auto" className="truncate text-[13px] font-medium">{a.app || t("req.unknownApp")}</div>
              <div className="flex items-center gap-1.5 text-[11px] text-muted">
                {a.active > 0 && <span className="h-1.5 w-1.5 shrink-0 rounded-full bg-good" />}
                <span>{t("req.appCounts", { open: a.active, n: a.requests })}</span>
              </div>
            </div>
            <div className="w-36 shrink-0 text-end font-mono text-[11.5px] tabular-nums" data-testid="req-app-speed">
              {a.upBps + a.downBps > 0 ? (
                <>
                  <div className="text-fg">↓{speed(a.downBps)}</div>
                  <div className="text-muted">↑{speed(a.upBps)}</div>
                </>
              ) : (
                <div className="text-muted">—</div>
              )}
            </div>
            <div className="w-20 shrink-0 text-end font-mono text-[11px] tabular-nums text-muted">
              <div>{bytes(a.up + a.down)}</div>
              <div className="text-[10.5px]">{t("req.appTotal")}</div>
            </div>
            <ChevronRight size={14} className="shrink-0 text-muted" />
          </button>
        ))}
      </div>
    </div>
  );
}
