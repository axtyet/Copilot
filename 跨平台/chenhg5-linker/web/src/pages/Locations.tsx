import { changeText, delayFailure } from "../errors";
import { useEffect, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { Check, ChevronDown, ClipboardPaste, Crosshair, LayoutGrid, Layers, List, Loader2, Pencil, RefreshCw, Rss, Sparkles, Trash2 } from "lucide-react";
import { api, type NodeInfo } from "../api";
import { useApp } from "../state";
import { chain, useT } from "../i18n";
import { countryName, placeOf, qualityOf, type Quality } from "../region";
import { autoMember, exitPath, lostMainGroup, mainGroup } from "../simple";
import { delayStale, Modal, PageHeader, PageLoad, ReasonButton, Segmented, usePoll, useToast } from "../components/ui";
import { HelperStaleNote } from "../components/Enhanced";
import {
  ActiveFilters,
  count,
  CurrentTag,
  currentBar,
  currentTint,
  DelayCell,
  DismissButton,
  FilterChips,
  FilterPopover,
  FilterSection,
  FilterSummary,
  SearchToggle,
  useDebounced,
  useDismissed,
  useStored,
} from "../components/filters";
import { Flag } from "../components/Flag";
import { AddSubscriptionDialog, ImportDialog } from "../components/dialogs";
import { LinesFromNote, LinesFromSwitch } from "../components/LinesFrom";
import { EditOverride, nodeMarks, OverrideMark, useUndoToast } from "../components/Overrides";
import { CheckButton, ServiceTags, UnlockNotes, useUnlock, works } from "../components/Unlock";

function Bars({ q, stale }: { q: Quality; stale?: boolean }) {
  const n = { great: 3, ok: 2, slow: 1, down: 0, unknown: 0 }[q];
  const tone = stale ? "bg-fg/30" : { great: "bg-good", ok: "bg-warn", slow: "bg-bad", down: "bg-bad", unknown: "bg-fg/20" }[q];
  return (
    <span className="flex items-end gap-[3px]" aria-hidden>
      {[1, 2, 3].map((i) => (
        <span key={i} className={`w-[4px] rounded-full ${i <= n ? tone : "bg-fg/15"}`} style={{ height: 5 + i * 4 }} />
      ))}
    </span>
  );
}

// DeleteLines asks before deleting lines added by hand.
function DeleteLines({ names, all, onClose, onDone }: { names: string[]; all: boolean; onClose: () => void; onDone: () => void }) {
  const { t } = useT();
  const toast = useToast();
  const [busy, setBusy] = useState(false);
  const remove = async () => {
    setBusy(true);
    try {
      toast.ok(changeText(await api.removeNodes(names), t));
      onDone();
    } catch (e) {
      toast.fail(e);
      setBusy(false);
    }
  };
  return (
    <Modal
      title={names.length === 1 ? t("loc.del.title1", { name: names[0] }) : t("loc.del.title", { n: names.length })}
      onClose={onClose}
      footer={
        <>
          <button className="btn-ghost" onClick={onClose}>
            {t("share.cancel")}
          </button>
          <button className="btn bg-bad text-white hover:bg-bad/90" disabled={busy} onClick={remove} data-delete-confirm>
            {t("loc.del.confirm")}
          </button>
        </>
      }
    >
      <div className="space-y-2 text-[13px]">
        <p>{t("loc.del.body")}</p>
        {all && <p className="text-warn">{t("loc.del.all")}</p>}
        {names.length > 1 && (
          <ul className="max-h-64 list-disc space-y-0.5 overflow-y-auto ps-5 text-[12px]">
            {names.map((n) => (
              <li key={n} className="break-words">
                {n}
              </li>
            ))}
          </ul>
        )}
      </div>
    </Modal>
  );
}

type Row = {
  name: string;
  nick?: string;
  code: string;
  place: string;
  label: string;
  measured: boolean;
  region: string;
  regionLabel: string;
  source: string;
  sourceLabel: string;
  text: string;
};

const MANUAL = "manual";
const OVERRIDE = "override"; // lines an override adds
const UNKNOWN = "?";

// DedupeLines asks before removing the hand-added copies of lines a
// subscription also serves.
function DedupeLines({ lines, onClose, onDone }: { lines: NodeInfo[]; onClose: () => void; onDone: () => void }) {
  const { t } = useT();
  const toast = useToast();
  const undo = useUndoToast(onDone);
  const [busy, setBusy] = useState(false);
  const remove = async () => {
    setBusy(true);
    try {
      await undo(await api.removeDuplicateLines());
      onDone();
      onClose();
    } catch (e) {
      toast.fail(e);
      setBusy(false);
    }
  };
  return (
    <Modal
      title={t("loc.dup.confirmTitle", { n: lines.length })}
      onClose={onClose}
      footer={
        <>
          <button className="btn-ghost" onClick={onClose}>
            {t("share.cancel")}
          </button>
          <button className="btn bg-bad text-white hover:bg-bad/90" disabled={busy} onClick={remove} data-dedupe-confirm>
            {busy && <Loader2 size={13} className="animate-spin" />} {t("loc.dup.confirm")}
          </button>
        </>
      }
    >
      <div className="space-y-2 text-[13px]">
        <p>{t("loc.dup.body", { n: lines.length })}</p>
        <ul className="max-h-64 space-y-0.5 overflow-y-auto text-[12px]">
          {lines.map((n) => (
            <li key={n.name} className="flex gap-2">
              <span dir="auto" className="min-w-0 flex-1 truncate">{n.name}</span>
              <span className="shrink-0 text-muted">{n.same_as_subscription}</span>
            </li>
          ))}
        </ul>
      </div>
    </Modal>
  );
}

export default function Locations() {
  const { status, refresh, delays, runTest, testing, regions } = useApp();
  const { t, lang } = useT();
  const toast = useToast();
  const [dialog, setDialog] = useState<"import" | "sub">();
  const [subURL, setSubURL] = useState("");
  const group = mainGroup(status);
  const auto = autoMember(status);
  // Nested groups other than Auto are choices of their own, above the list;
  // the list, its filters and counts are the lines.
  const groupNames = useMemo(() => new Set((status?.groups ?? []).map((g) => g.name)), [status?.groups]);
  const choices = (group?.members ?? []).filter((m) => m !== auto && m !== "DIRECT" && m !== "REJECT");
  const subGroups = choices.filter((m) => groupNames.has(m));
  const members = useMemo(() => choices.filter((m) => !groupNames.has(m)), [choices.join("\n"), groupNames]); // eslint-disable-line react-hooks/exhaustive-deps
  const nicks = status?.nicknames ?? {};
  const [editing, setEditing] = useState<string>();
  const [draft, setDraft] = useState("");

  // Filters, grouping, sorting and folded groups.
  const [src, pickSrc] = useStored("linker.loc.src", "all");
  const [region, pickRegion] = useStored("linker.loc.region", "all");
  const [q, setQ] = useStored("linker.loc.q", "");
  const qd = useDebounced(q);
  const [byS, setBy] = useStored("linker.loc.by", "place", (v) => ["place", "sub", "none"].includes(v));
  const [sortS, setSort] = useStored("linker.loc.sort", "default", (v) => ["default", "speed"].includes(v));
  const by = byS as "place" | "sub" | "none";
  const sort = sortS as "default" | "speed";
  const pickBy = (v: "place" | "sub" | "none") => setBy(v);
  const pickSort = (v: "default" | "speed") => setSort(v);
  const [viewS, setView] = useStored("linker.loc.view", "list", (v) => ["list", "card"].includes(v));
  const view = viewS as "list" | "card";
  const [foldedS, setFoldedS] = useStored("linker.loc.folded", "[]");
  const folded = useMemo(() => {
    try {
      return new Set(JSON.parse(foldedS) as string[]);
    } catch {
      return new Set<string>();
    }
  }, [foldedS]);
  const [flash, setFlash] = useState<string>();
  const fold = (key: string, on: boolean) => {
    const next = new Set(folded);
    if (on) next.add(key);
    else next.delete(key);
    setFoldedS(JSON.stringify([...next]));
  };
  // Service checks (not in the phone apps): each line's last results, and
  // "Works with" a service.
  const unlockOn = !!status?.features?.unlock;
  const unl = useUnlock(unlockOn, !!status?.running);
  const off = !!status && !status.running;
  const unlockResults = unlockOn ? unl.data?.results : undefined;
  const targets = useMemo(() => (unlockOn ? (unl.data?.targets ?? []) : []), [unlockOn, unl.data?.targets]);
  const [worksWith, pickWorks] = useStored("linker.loc.works", "all");
  const clear = () => (pickSrc("all"), pickRegion("all"), pickWorks("all"), setQ(""));

  // Every line once, with what the filters need.
  const nodesPoll = usePoll(api.nodes, 30000);
  const sources = nodesPoll.data?.nodes;
  const sourceMap = useMemo(() => new Map((sources ?? []).map((n) => [n.name, n.source])), [sources]);
  // Lines restored without credentials: marked until their link is added again.
  const missing = useMemo(() => new Set((sources ?? []).filter((n) => n.missing_credentials).map((n) => n.name)), [sources]);
  const missingTag = (name: string) =>
    missing.has(name) && (
      <button
        className="shrink-0 rounded bg-bad/15 px-1.5 text-[10.5px] font-medium text-bad hover:bg-bad/25"
        title={t("loc.missingCredsHint")}
        data-missing-credentials={name}
        onClick={(e) => {
          e.stopPropagation();
          setDialog("import");
        }}
      >
        {t("loc.missingCreds")}
      </button>
    );
  // Lines an override added or changed carry a tag that opens it.
  const nodeMap = useMemo(() => new Map((sources ?? []).map((n) => [n.name, n])), [sources]);
  const [override, setOverride] = useState<string>();
  const marks = (name: string) =>
    nodeMarks(nodeMap.get(name), t).map((m) => <OverrideMark key={m.text} text={m.text} title={m.title} onOpen={() => setOverride(m.name)} />);
  // A hand-added line a subscription also serves is the same line: listed
  // once, under the subscription. When the group has both copies, the row
  // is the one chosen now, else the hand-added one (what groups and rules
  // name).
  const chosen = group?.selected;
  const shown = useMemo(() => {
    const on = new Set(members);
    const hide = new Set<string>();
    for (const n of sources ?? []) {
      if (!n.same_as || !on.has(n.name) || !on.has(n.same_as)) continue;
      hide.add(chosen === n.same_as ? n.name : n.same_as);
    }
    return members.filter((m) => !hide.has(m));
  }, [members, sources, chosen]);
  const all = useMemo<Row[]>(
    () =>
      shown.map((m) => {
        const p = placeOf(m, lang, regions[m]?.country, regions[m]?.city);
        const n = nodeMap.get(m);
        const s = sourceMap.get(m) ?? "profile";
        const sub = n?.same_as_subscription || (s.startsWith("subscription:") ? s.slice("subscription:".length) : "");
        const nick = nicks[m];
        return {
          name: m,
          nick,
          ...p,
          region: p.code || UNKNOWN,
          regionLabel: p.code ? countryName(p.code, lang) : p.place,
          source: sub ? `sub:${sub}` : n?.added_by ? OVERRIDE : MANUAL,
          sourceLabel: sub || (n?.added_by ? t("loc.fromOverride") : t("loc.manual")),
          text: `${m} ${nick ?? ""} ${p.place} ${p.label} ${regions[m]?.ip ?? ""}`.toLowerCase(),
        };
      }),
    // nicks is a new object each poll; its content is what matters.
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [shown, lang, regions, sourceMap, nodeMap, JSON.stringify(nicks), t],
  );
  // Hand-added copies of subscription lines, for the notice.
  const dupes = useMemo(() => (sources ?? []).filter((n) => n.same_as), [sources]);
  const [deduping, setDeduping] = useState(false);
  const needle = qd.trim().toLowerCase();
  const bySearch = useMemo(() => (needle ? all.filter((r) => r.text.includes(needle)) : all), [all, needle]);
  // Each facet counts the lines the other filters leave.
  // Services some line has a result for, for "Works with"; one that is
  // gone from the list or the results shows every line.
  const worksOptions = useMemo(
    () => targets.filter((tg) => Object.values(unlockResults ?? {}).some((m) => m[tg.id])).map((tg) => [tg.id, tg.name] as [string, string]),
    [targets, unlockResults],
  );
  const worksOn = worksWith !== "all" && worksOptions.some(([k]) => k === worksWith) ? worksWith : "all";
  const worksOk = (r: Row, svc = worksOn) => svc === "all" || works(unlockResults?.[r.name]?.[svc]);
  const srcCounts = useMemo(
    () =>
      count(
        bySearch.filter((r) => (region === "all" || r.region === region) && worksOk(r)),
        (r) => r.source,
      ),
    [bySearch, region, worksOn, unlockResults], // eslint-disable-line react-hooks/exhaustive-deps
  );
  const regionCounts = useMemo(
    () =>
      count(
        bySearch.filter((r) => (src === "all" || r.source === src) && worksOk(r)),
        (r) => r.region,
      ),
    [bySearch, src, worksOn, unlockResults], // eslint-disable-line react-hooks/exhaustive-deps
  );
  const srcOptions = useMemo(() => {
    const subs = [...new Map(all.filter((r) => r.source !== MANUAL && r.source !== OVERRIDE).map((r) => [r.source, r.sourceLabel])).entries()].sort((a, b) => a[1].localeCompare(b[1]));
    return [
      ...(all.some((r) => r.source === MANUAL) ? [[MANUAL, t("loc.manual")] as [string, string]] : []),
      ...(all.some((r) => r.source === OVERRIDE) ? [[OVERRIDE, t("loc.fromOverride")] as [string, string]] : []),
      ...subs,
    ];
  }, [all, t]);
  const regionOptions = useMemo(
    () =>
      [...new Map(all.map((r) => [r.region, r.regionLabel])).entries()].sort(
        (a, b) =>
          // Lines of unknown region last; the rest by how many lines.
          (a[0] === UNKNOWN ? 1 : 0) - (b[0] === UNKNOWN ? 1 : 0) || (regionCounts.get(b[0]) ?? 0) - (regionCounts.get(a[0]) ?? 0) || a[1].localeCompare(b[1]),
      ),
    [all, regionCounts],
  );
  // A remembered filter whose subscription or region is gone shows everything.
  const srcOn = src !== "all" && srcOptions.some(([k]) => k === src) ? src : "all";
  const regionOn = region !== "all" && regionOptions.some(([k]) => k === region) ? region : "all";
  const rows = useMemo(() => {
    const out = bySearch.filter((r) => (srcOn === "all" || r.source === srcOn) && (regionOn === "all" || r.region === regionOn) && worksOk(r));
    if (sort === "speed") {
      const speedOf = (name: string) => {
        const d = delays[name];
        return d?.error ? 1e9 : (d?.ms ?? 1e8);
      };
      out.sort((a, b) => speedOf(a.name) - speedOf(b.name));
    }
    return out;
  }, [bySearch, srcOn, regionOn, sort, delays, worksOn, unlockResults]); // eslint-disable-line react-hooks/exhaustive-deps
  // How many lines work with each service, among those the other filters leave.
  const worksCounts = useMemo(() => {
    const left = bySearch.filter((r) => (srcOn === "all" || r.source === srcOn) && (regionOn === "all" || r.region === regionOn));
    return new Map(worksOptions.map(([k]) => [k, left.filter((r) => worksOk(r, k)).length]));
  }, [bySearch, srcOn, regionOn, worksOptions, unlockResults]); // eslint-disable-line react-hooks/exhaustive-deps
  const filtered = rows.length !== all.length;
  const sections = useMemo(() => {
    const m = new Map<string, { label: string; code?: string; rows: Row[] }>();
    for (const r of rows) {
      const key = by === "sub" ? r.source : by === "place" ? r.region : "";
      const s = m.get(key) ?? {
        label: by === "sub" ? r.sourceLabel : by === "place" ? r.regionLabel : "",
        code: by === "place" ? r.code : undefined,
        rows: [],
      };
      s.rows.push(r);
      m.set(key, s);
    }
    const list = [...m.entries()];
    // Subscriptions first, then lines overrides add, then those added by hand.
    const rank = (k: string) => (k === MANUAL ? 2 : k === OVERRIDE ? 1 : 0);
    if (by === "sub" && sort === "default") list.sort((a, b) => rank(a[0]) - rank(b[0]) || a[1].label.localeCompare(b[1].label));
    return list;
  }, [rows, by, sort]);

  // What traffic uses now.
  const { path, exit } = exitPath(status);
  const selected = group?.selected;
  const viaGroup = path.length > 1; // the main group's choice is itself a group
  const current = exit && exit !== "DIRECT" && exit !== "REJECT" ? exit : undefined;
  const tagFor = (name: string) =>
    name !== current ? undefined : selected === name ? t("loc.current") : selected === auto ? t("loc.autoUsing") : t("loc.exitNow");

  const saveNick = async (name: string, label: string) => {
    setEditing(undefined);
    const v = draft.trim();
    const next = v === "" || v === label || v === name ? "" : v;
    if (next === (nicks[name] ?? "")) return;
    try {
      await api.setNickname(name, next);
      refresh();
    } catch (e) {
      toast.fail(e);
    }
  };
  const choose = async (m: string) => {
    if (!group || group.selected === m) return;
    const { name, selected: before, members: had } = group;
    const place = (x: string) => (x === auto ? t("home.auto") : placeOf(x, lang, regions[x]?.country, regions[x]?.city).place);
    // Undo goes back to the choice before, unless the group has moved on
    // since (here, in the menu bar, by another client): then that stands.
    const undo = async () => {
      try {
        const now = (await api.status()).groups?.find((g) => g.name === name)?.selected;
        if (now !== m) {
          toast.info(t("loc.undoStale"));
          return;
        }
        await api.select(name, before!);
        toast.ok(t("loc.undone", { place: place(before!) }), { about: "line" });
      } catch (e) {
        toast.fail(e);
      } finally {
        refresh();
      }
    };
    try {
      await api.select(name, m);
      refresh();
      toast.ok(t("loc.switched", { place: place(m) }), {
        about: "line",
        action: before && had.includes(before) ? { label: t("ovr.undo"), run: undo } : undefined,
      });
    } catch (e) {
      toast.fail(e);
    }
  };

  // A main group without an automatic member gets one from the card.
  const [addingAuto, setAddingAuto] = useState(false);
  // So does a profile whose main group was made automatic itself, which
  // left no lines to choose here: that brings them back.
  const lost = lostMainGroup(status);
  const addAuto = async () => {
    setAddingAuto(true);
    try {
      const ch = await api.addAutoGroup(t("loc.autoName"));
      refresh();
      toast.ok(lost ? changeText(ch, t) : t("loc.autoAdded"));
    } catch (e) {
      toast.fail(e);
    } finally {
      setAddingAuto(false);
    }
  };

  // Show the current line: clear filters that hide it, open its group,
  // scroll to it and highlight it for a moment.
  const listRef = useRef<HTMLDivElement>(null);
  // The filter row stays at the top while the lines scroll under it;
  // stuck draws the line that sets it apart from them.
  const barRef = useRef<HTMLDivElement>(null);
  const [stuck, setStuck] = useState(false);
  const onListScroll = () => {
    const list = listRef.current;
    const bar = barRef.current;
    setStuck(!!list && !!bar && list.scrollTop > 0 && bar.getBoundingClientRect().top <= list.getBoundingClientRect().top + 1);
  };
  // Filtering or reordering from the pinned row shows the new list from its
  // start, not from the middle.
  const listed = [regionOn, srcOn, worksOn, needle, by, sort].join("\n");
  const listedBefore = useRef(listed);
  useLayoutEffect(() => {
    if (listedBefore.current === listed) return;
    listedBefore.current = listed;
    const list = listRef.current;
    const above = barRef.current?.previousElementSibling;
    if (!stuck || !list) return;
    // 12px: the row's own margin, so it stops right at the top.
    list.scrollTop = above ? list.scrollTop + above.getBoundingClientRect().bottom - list.getBoundingClientRect().top + 12 : 0;
  }, [listed]); // eslint-disable-line react-hooks/exhaustive-deps
  // auto is the first look at the page: scroll only, without clearing
  // filters or the highlight.
  const locate = (auto = false) => {
    if (!current) return;
    const r = all.find((x) => x.name === current);
    if (!r) return;
    if (!rows.some((x) => x.name === current)) {
      if (auto) return;
      clear();
    }
    const key = by === "sub" ? r.source : by === "place" ? r.region : "";
    if (folded.has(`${by}:${key}`)) fold(`${by}:${key}`, false);
    if (!auto) setFlash(current);
    setTimeout(() => {
      listRef.current?.querySelector(`[data-line="${CSS.escape(current)}"]`)?.scrollIntoView({ block: "center", behavior: auto ? "auto" : "smooth" });
    }, 60);
    if (!auto) setTimeout(() => setFlash(undefined), 1800);
  };
  // Opening the page shows the current line, once its list is there.
  const shownOnce = useRef(false);
  useEffect(() => {
    if (shownOnce.current || !current || !all.some((r) => r.name === current)) return;
    shownOnce.current = true;
    locate(true);
  }); // eslint-disable-line react-hooks/exhaustive-deps

  const testNames = rows.map((r) => r.name);
  // Lines added by hand can be deleted here; a subscription's go with it,
  // an override's with the override.
  const [deleting, setDeleting] = useState<string[]>();
  // A copy of a subscription line is removed by the notice above the list.
  const own = (name: string) => nodeMap.get(name)?.source === "profile" && !nodeMap.get(name)?.added_by && !nodeMap.get(name)?.same_as;
  const failedIn = (list: Row[]) => list.filter((r) => own(r.name) && !testing.has(r.name) && delays[r.name]?.error && !delayStale(delays[r.name]?.at)).map((r) => r.name);
  const failed = failedIn(rows);
  // Both notices can be closed, until there is a line they did not name.
  const [dupesClosed, closeDupes] = useDismissed("linker.loc.dupesClosed", dupes.map((n) => n.name));
  const [failedClosed, closeFailed] = useDismissed("linker.loc.failedClosed", failed, () => failedIn(all));
  const deleteButton = (name: string) =>
    own(name) && (
      <button
        className="shrink-0 rounded p-0.5 text-muted opacity-0 transition-opacity hover:text-bad focus:opacity-100 group-hover:opacity-100"
        aria-label={t("loc.del.one", { name })}
        title={t("loc.del.one", { name })}
        data-delete-line={name}
        onClick={(e) => {
          e.stopPropagation();
          setDeleting([name]);
        }}
        onKeyDown={(e) => e.stopPropagation()}
      >
        <Trash2 size={12} />
      </button>
    );
  const cur = current ? all.find((r) => r.name === current) : undefined;
  const curPlace = current ? (cur ?? { ...placeOf(current, lang, regions[current]?.country, regions[current]?.city), nick: nicks[current] }) : undefined;
  const curLabel = curPlace
    ? `${curPlace.place} · ${curPlace.nick || curPlace.label}${viaGroup ? ` (${t("loc.currentVia", { chain: chain(lang, [...path, current!]) })})` : ""}`
    : "";

  // A plain function, not a component: an inner component would remount on
  // every render and the nickname field would lose focus while typing.
  const row = ({ name, nick, code, place, label, measured, sourceLabel }: Row) => {
    const d = delays[name];
    const stale = delayStale(d?.at);
    const qu = qualityOf(d?.ms, d?.error);
    const fail = delayFailure(d, t);
    const tag = tagFor(name);
    const ip = measured ? regions[name]?.ip : undefined;
    return (
      <div
        key={name}
        data-line={name}
        role="button"
        tabIndex={0}
        aria-current={tag ? "true" : undefined}
        onClick={() => editing !== name && choose(name)}
        onKeyDown={(e) => e.key === "Enter" && editing !== name && choose(name)}
        className={`group relative flex w-full cursor-pointer items-center gap-4 px-5 py-3.5 text-start transition-colors ${
          flash === name ? "bg-accent/20" : tag ? currentTint : "hover:bg-fg/[0.03]"
        }`}
      >
        {tag && currentBar}
        <Flag code={code} size={26} />
        <div className="min-w-0 flex-1">
          {editing === name ? (
            <input
              autoFocus
              onFocus={(e) => e.currentTarget.setSelectionRange(e.currentTarget.value.length, e.currentTarget.value.length)}
              className="field h-7 w-full max-w-sm px-2 text-[14px]"
              value={draft}
              maxLength={40}
              placeholder={label}
              aria-label={t("loc.nickname")}
              onClick={(e) => e.stopPropagation()}
              onChange={(e) => setDraft(e.target.value)}
              onBlur={() => saveNick(name, label)}
              onKeyDown={(e) => {
                e.stopPropagation();
                if (e.key === "Enter") saveNick(name, label);
                if (e.key === "Escape") setEditing(undefined);
              }}
            />
          ) : (
            <div className="flex min-w-0 items-center gap-1.5">
              <span dir="auto" className="max-w-[65%] shrink-0 truncate text-[14px] font-medium" title={nick ? label : undefined}>
                {nick || label}
              </span>
              {tag && <CurrentTag>{tag}</CurrentTag>}
              {missingTag(name)}
              {marks(name)}
              <button
                className="shrink-0 rounded p-0.5 text-muted opacity-0 transition-opacity hover:text-fg focus:opacity-100 group-hover:opacity-100"
                aria-label={t("loc.nickname")}
                title={t("loc.nickname")}
                onClick={(e) => {
                  e.stopPropagation();
                  setDraft(nick || label);
                  setEditing(name);
                }}
              >
                <Pencil size={12} />
              </button>
              {deleteButton(name)}
            </div>
          )}
          <div className="truncate text-[12px] text-muted">
            {place}
            {ip && <span className="font-mono"> · {ip}</span>} · {measured ? t("loc.measured") : t("loc.guessed")}
            {by !== "sub" && <span> · {sourceLabel}</span>}
            {nick && <span> · {label}</span>}
            {fail?.cause && <span className={stale ? "" : "text-bad"}> · {fail.cause}</span>}
          </div>
          <ServiceTags results={unlockResults?.[name]} targets={targets} />
        </div>
        {testing.has(name) ? <Loader2 size={14} className="animate-spin text-muted" aria-label={t("loc.testing")} /> : <Bars q={qu} stale={stale} />}
        <DelayCell d={d} className="w-20 shrink-0" />
        <span className={`flex h-5 w-5 items-center justify-center rounded-full ${selected === name ? "bg-accent text-bg" : ""}`}>
          {selected === name && <Check size={12} strokeWidth={3} />}
        </span>
      </div>
    );
  };

  // choice is a group that can be picked instead of a line (Automatic
  // first), as a row like the lines below it.
  const offerAuto = !auto && !!group && members.length >= 2;
  const choiceIcon = (icon: ReactNode) => (
    <span className="flex h-[26px] w-[26px] shrink-0 items-center justify-center rounded-full bg-fg/[0.06] text-muted">{icon}</span>
  );
  const choice = (name: string, icon: ReactNode, title: string, hint: string) => {
    const on = selected === name;
    return (
      <button
        key={name}
        data-group-choice={name}
        aria-current={on ? "true" : undefined}
        onClick={() => choose(name)}
        className={`relative flex w-full items-center gap-4 px-5 py-3.5 text-start transition-colors ${on ? currentTint : "hover:bg-fg/[0.03]"}`}
      >
        {on && currentBar}
        {choiceIcon(icon)}
        <div className="min-w-0 flex-1">
          <div dir="auto" className="truncate text-[14px] font-medium">{title}</div>
          <div className="truncate text-[12px] text-muted">{hint}</div>
        </div>
        <span className={`flex h-5 w-5 items-center justify-center rounded-full ${on ? "bg-accent text-bg" : ""}`}>{on && <Check size={12} strokeWidth={3} />}</span>
      </button>
    );
  };

  // card is a line in the card view: the same facts as a row, in a tile.
  const card = ({ name, nick, code, place, label, sourceLabel }: Row) => {
    const d = delays[name];
    const fail = delayFailure(d, t);
    const stale = delayStale(d?.at);
    const tag = tagFor(name);
    return (
      <div
        key={name}
        data-line={name}
        role="button"
        tabIndex={0}
        aria-current={tag ? "true" : undefined}
        onClick={() => choose(name)}
        onKeyDown={(e) => e.key === "Enter" && choose(name)}
        className={`card group relative flex cursor-pointer flex-col gap-1.5 px-3.5 py-3 text-start transition-all ${
          flash === name ? "bg-accent/20" : tag ? `${currentTint} shadow-[0_0_0_1.5px_rgb(var(--accent))]` : "hover:shadow-[0_0_0_1px_rgb(var(--accent2)/0.4)]"
        }`}
      >
        <div className="flex min-w-0 items-center gap-2">
          <Flag code={code} size={18} />
          <span dir="auto" className="min-w-0 flex-1 truncate text-[13.5px] font-medium" title={nick ? label : name}>
            {nick || label}
          </span>
          {missingTag(name)}
          {deleteButton(name)}
        </div>
        <div className="flex min-w-0 items-end gap-2">
          <div className="min-w-0 flex-1 text-[11.5px] text-muted">
            <div className="truncate">
              {place}
              {by !== "sub" && ` · ${sourceLabel}`}
            </div>
            {/* The tag has a line of its own, so the name and place keep their width. */}
            {(tag || fail?.cause || nodeMarks(nodeMap.get(name), t).length > 0) && (
              <div className="mt-0.5 flex min-w-0 items-center gap-1.5">
                {tag && <CurrentTag>{tag}</CurrentTag>}
                {marks(name)}
                {fail?.cause && <span className={`truncate ${stale ? "" : "text-bad"}`}>{fail.cause}</span>}
              </div>
            )}
            <ServiceTags results={unlockResults?.[name]} targets={targets} />
          </div>
          {testing.has(name) ? <Loader2 size={13} className="mb-0.5 animate-spin text-muted" aria-label={t("loc.testing")} /> : <DelayCell d={d} className="shrink-0" />}
        </div>
      </div>
    );
  };

  return (
    <>
      <PageHeader title={t("loc.title")} subtitle={t("loc.subtitle")}>
        <LinesFromSwitch />
        <ReasonButton
          className="btn-ghost"
          // Tests and checks go through the core's lines: none while it is off.
          off={off && testNames.length > 0 ? t("loc.testOff") : undefined}
          disabled={!status || testNames.length === 0}
          onClick={() => runTest(testNames).catch(toast.fail)}
          data-test-lines
        >
          <RefreshCw size={13} /> {filtered ? t("loc.testN", { n: testNames.length }) : t("loc.test")}
        </ReasonButton>
        {unlockOn && <CheckButton u={unl} lines={testNames} disabled={!status} off={off} />}
        <button className="btn-ghost" onClick={() => setDialog("import")}>
          <ClipboardPaste size={13} /> {t("loc.add")}
        </button>
      </PageHeader>
      {/* 2px of room at the top, or the first card's outline is cut off. */}
      <div ref={listRef} onScroll={onListScroll} className="-mt-0.5 flex-1 scroll-pt-14 space-y-5 overflow-y-auto overflow-x-hidden px-10 pb-10 pt-0.5">
        <HelperStaleNote />
        <LinesFromNote />
        {!dupesClosed && (
          <div className="card flex items-center gap-3 border-s-[3px] border-accent p-4 text-[13px]" role="status" data-dup-lines={dupes.length}>
            <div className="min-w-0 flex-1">
              <div className="font-medium">{t("loc.dup.title", { n: dupes.length })}</div>
              <div className="mt-0.5 text-[12px] text-muted">{t("loc.dup.hint")}</div>
            </div>
            <button className="btn-ghost shrink-0" onClick={() => setDeduping(true)} data-dedupe>
              {t("loc.dup.action")}
            </button>
            <DismissButton onClick={closeDupes} className="-ms-1.5 -me-1.5" />
          </div>
        )}
        {unlockOn && <UnlockNotes u={unl} />}
        {!failedClosed && (
          <div className="flex items-center gap-2 text-[12px] text-muted" role="status" data-failed-lines={failed.length}>
            <span>{t("loc.del.failed", { n: failed.length })}</span>
            <button className="font-medium text-accent hover:underline" onClick={() => setDeleting(failed)}>
              {t("loc.del.failedAction")}
            </button>
            {/* As tall as the text beside it, so the line keeps its height. */}
            <DismissButton onClick={closeFailed} className="-my-1 -ms-1 !h-6 !w-6" />
          </div>
        )}
        {selected === "DIRECT" && members.length > 0 && (
          <div className="card flex items-center gap-3 border-s-[3px] border-accent p-4 text-[13px]" role="status">
            <div className="min-w-0 flex-1">
              <div className="font-medium">{t("loc.directNow")}</div>
              <div className="mt-0.5 text-[12px] text-muted">{t("loc.directNowHint")}</div>
            </div>
          </div>
        )}
        {(auto || offerAuto || subGroups.length > 0) && (
          <div className="card divide-y divide-line/70 overflow-hidden" data-choices>
            {auto && choice(auto, <Sparkles size={14} />, t("home.auto"), t("loc.autoBody"))}
            {offerAuto && (
              <div className="flex w-full items-center gap-4 px-5 py-3.5" data-auto-add>
                {choiceIcon(<Sparkles size={14} />)}
                <div className="min-w-0 flex-1">
                  <div className="truncate text-[14px] font-medium">{t("home.auto")}</div>
                  <div className="truncate text-[12px] text-muted">{t("loc.autoBody")}</div>
                </div>
                <button className="btn-ghost shrink-0" aria-label={t("loc.autoAddLabel")} disabled={addingAuto} onClick={addAuto}>
                  {t("loc.autoAdd")}
                </button>
              </div>
            )}
            {subGroups.map((name) => {
              const g = status?.groups?.find((x) => x.name === name);
              const using = g?.now || g?.selected;
              return choice(name, <Layers size={14} />, name, `${t("loc.groupChoice")}${using ? ` · ${t("loc.groupUsing", { name: nicks[using] || using })}` : ""}`);
            })}
          </div>
        )}
        {members.length > 0 && (
          // As wide as the list, so nothing shows beside it, and 8px taller
          // above and below; the margins give those back.
          // -top-0.5: over the list's own 2px of room, where lines would show.
          <div
            ref={barRef}
            className={`sticky -top-0.5 z-20 -mx-10 !-mb-2 !mt-3 border-b bg-bg px-10 py-2 first:!-mt-2 ${stuck ? "border-line" : "border-transparent"}`}
            data-filters
            data-stuck={stuck || undefined}
          >
            <div className="flex items-center gap-2">
              {regionOptions.length > 1 ? (
                <FilterChips
                  fit
                  max={5}
                  label={t("loc.filterRegion")}
                  value={regionOn}
                  onChange={pickRegion}
                  // A region other filters leave empty gives its place to one with lines.
                  options={regionOptions
                    .filter(([k]) => (regionCounts.get(k) ?? 0) > 0 || k === regionOn)
                    .map(([k, label]) => ({
                      key: k,
                      label: (
                        <>
                          {k !== UNKNOWN && <Flag code={k} size={14} />}
                          {label}
                        </>
                      ),
                      title: label,
                      count: regionCounts.get(k) ?? 0,
                    }))}
                />
              ) : (
                <div className="flex-1" />
              )}
              <SearchToggle hotkey value={q} onChange={setQ} placeholder={t("loc.search")} />
              <FilterPopover count={(srcOn !== "all" ? 1 : 0) + (worksOn !== "all" ? 1 : 0)}>
                {srcOptions.length > 1 && (
                  <FilterSection label={t("loc.filterSource")}>
                    <FilterChips
                      compact
                      max={12}
                      label={t("loc.filterSource")}
                      value={srcOn}
                      onChange={pickSrc}
                      options={srcOptions.map(([k, label]) => ({ key: k, label, count: srcCounts.get(k) ?? 0 }))}
                    />
                  </FilterSection>
                )}
                {worksOptions.some(([k]) => (worksCounts.get(k) ?? 0) > 0 || k === worksOn) && (
                  <FilterSection label={t("unl.worksWith")}>
                    <FilterChips
                      compact
                      max={12}
                      label={t("unl.worksWith")}
                      value={worksOn}
                      onChange={pickWorks}
                      // A service no line left here works with gives its place to one with lines.
                      options={worksOptions
                        .filter(([k]) => (worksCounts.get(k) ?? 0) > 0 || k === worksOn)
                        .map(([k, label]) => ({ key: k, label, count: worksCounts.get(k) ?? 0 }))}
                    />
                  </FilterSection>
                )}
                <FilterSection label={t("loc.group")}>
                  <Segmented
                    value={by}
                    options={[
                      { value: "place" as const, label: t("loc.byPlace") },
                      { value: "sub" as const, label: t("loc.bySub") },
                      { value: "none" as const, label: t("loc.noGroup") },
                    ]}
                    onChange={pickBy}
                  />
                </FilterSection>
                <FilterSection label={t("loc.sort")}>
                  <Segmented
                    value={sort}
                    options={[
                      { value: "default" as const, label: t("loc.sortDefault") },
                      { value: "speed" as const, label: t("loc.sortSpeed") },
                    ]}
                    onChange={pickSort}
                  />
                </FilterSection>
              </FilterPopover>
              {cur && (
                <button
                  className="btn-ghost h-8 w-8 shrink-0 justify-center px-0"
                  onClick={() => locate()}
                  title={t("loc.locateCurrent", { name: curLabel })}
                  aria-label={t("loc.locateCurrent", { name: curLabel })}
                  data-locate
                >
                  <Crosshair size={14} />
                </button>
              )}
              <div className="inline-flex shrink-0 rounded-lg bg-fg/[0.06] p-0.5" role="group" aria-label={t("loc.view")}>
                {(
                  [
                    ["list", List, t("loc.viewList")],
                    ["card", LayoutGrid, t("loc.viewCards")],
                  ] as const
                ).map(([v, Icon, label]) => (
                  <button
                    key={v}
                    type="button"
                    aria-pressed={view === v}
                    aria-label={label}
                    title={label}
                    onClick={() => setView(v)}
                    className={`flex h-7 w-8 items-center justify-center rounded-md transition-all ${view === v ? "bg-panel text-fg shadow-sm" : "text-muted hover:text-fg"}`}
                  >
                    <Icon size={14} />
                  </button>
                ))}
              </div>
            </div>
          </div>
        )}
        {members.length > 0 && (filtered || needle !== "" || srcOn !== "all" || worksOn !== "all") && (
          <div className="!mt-2 space-y-2">
            <ActiveFilters
              items={[
                ...(srcOn !== "all" ? [{ key: "src", label: srcOptions.find(([k]) => k === srcOn)?.[1] ?? srcOn, clear: () => pickSrc("all") }] : []),
                ...(worksOn !== "all"
                  ? [{ key: "works", label: t("unl.worksWithName", { name: worksOptions.find(([k]) => k === worksOn)?.[1] ?? worksOn }), clear: () => pickWorks("all") }]
                  : []),
              ]}
            />
            <FilterSummary active={filtered || needle !== ""} onClear={clear} text={t("loc.shown", { n: rows.length, total: all.length })} />
          </div>
        )}
        {members.length > 0 && rows.length === 0 && (
          <div className="card flex flex-col items-center gap-2 p-8 text-center text-[13px]">
            <p className="text-muted">{t("loc.noMatch")}</p>
            <button className="btn-ghost" onClick={clear}>
              {t("loc.clear")}
            </button>
          </div>
        )}
        {sections.map(([key, s]) => {
          const id = `${by}:${key}`;
          const closed = !!key && folded.has(id);
          return (
            // content-visibility: sections off screen are not laid out, so
            // hundreds of lines scroll and filter smoothly.
            <section
              key={id}
              style={{
                contentVisibility: "auto",
                containIntrinsicSize: `auto ${closed ? 28 : 40 + (view === "card" ? Math.ceil(s.rows.length / 3) * 86 : s.rows.length * 64)}px`,
              }}
            >
              {key && (
                <h2 className="mb-2">
                  <button
                    className="flex items-center gap-2 text-[13px] font-medium text-muted hover:text-fg"
                    aria-expanded={!closed}
                    onClick={() => fold(id, !closed)}
                  >
                    <ChevronDown size={14} className={`transition-transform ${closed ? "-rotate-90" : ""}`} />
                    {s.code && <Flag code={s.code} size={14} />}
                    {s.label}
                    <span className="text-[12px] font-normal tabular-nums">{s.rows.length}</span>
                  </button>
                </h2>
              )}
              {!closed &&
                (view === "card" ? (
                  <div className="grid gap-2.5 p-px [grid-template-columns:repeat(auto-fill,minmax(12rem,1fr))]" data-cards>
                    {s.rows.map((r) => card(r))}
                  </div>
                ) : (
                  <div className="card divide-y divide-line/70 overflow-hidden">{s.rows.map((r) => row(r))}</div>
                ))}
            </section>
          );
        })}
        {lost && (
          <div className="card flex flex-col items-center gap-3 p-10 text-center" data-lines-lost>
            <p className="font-medium">{t("loc.lostTitle")}</p>
            <p className="max-w-md text-[13px] text-muted">{t("loc.lostBody")}</p>
            <button className="btn-primary" disabled={addingAuto} onClick={addAuto}>
              {t("loc.lostAction")}
            </button>
          </div>
        )}
        {!status && <PageLoad onRetry={refresh} />}
        {status && !lost && members.length === 0 && subGroups.length === 0 && (
          <div className="card flex flex-col items-center gap-3 p-10 text-center">
            <p className="text-muted">{t("home.welcomeBody")}</p>
            <div className="flex gap-2">
              <button className="btn-primary" onClick={() => setDialog("import")}>
                <ClipboardPaste size={13} /> {t("home.pasteLink")}
              </button>
              <button className="btn-ghost" onClick={() => setDialog("sub")}>
                <Rss size={13} /> {t("home.addSub")}
              </button>
            </div>
          </div>
        )}
      </div>
      {deduping && (
        <DedupeLines
          lines={dupes}
          onClose={() => setDeduping(false)}
          onDone={() => {
            nodesPoll.reload();
            refresh();
          }}
        />
      )}
      {deleting && (
        <DeleteLines
          names={deleting}
          all={members.length > 0 && members.every((m) => deleting.includes(m))}
          onClose={() => setDeleting(undefined)}
          onDone={() => (setDeleting(undefined), nodesPoll.reload(), refresh())}
        />
      )}
      {dialog === "import" && (
        <ImportDialog
          onClose={() => setDialog(undefined)}
          onDone={() => (setDialog(undefined), refresh(), nodesPoll.reload())}
          onSubscribe={(u) => (setSubURL(u), setDialog("sub"))}
        />
      )}
      {dialog === "sub" && (
        <AddSubscriptionDialog
          initialURL={subURL}
          onClose={() => (setDialog(undefined), setSubURL(""))}
          onDone={() => (setDialog(undefined), setSubURL(""), refresh())}
        />
      )}
      {override && <EditOverride name={override} onClose={() => setOverride(undefined)} onSaved={() => (nodesPoll.reload(), refresh())} />}
    </>
  );
}
