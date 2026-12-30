import { changeText } from "../errors";
import { Fragment, useState } from "react";
import { ArrowDownUp, ChevronDown, Download, Layers, Link2, Loader2, Pencil, Plus, RotateCcw, ScanSearch, Share2, Square, Trash2, Zap } from "lucide-react";
import { api, type Chain, type GroupState, type NodeInfo, type ProfileGroup } from "../api";
import { useApp } from "../state";
import { chain, dir, type T, useT } from "../i18n";
import { Empty, PageHeader, usePoll, useToast } from "../components/ui";
import { HelperStaleNote } from "../components/Enhanced";
import { count, CurrentTag, currentBar, currentTint, DelayCell, FilterChips, FilterSummary, SearchToggle, useDebounced, useStored } from "../components/filters";
import { Flag } from "../components/Flag";
import { countryName, placeOf } from "../region";
import { ImportDialog } from "../components/dialogs";
import { ExportDialog, ShareDialog } from "../components/NodeExport";
import { EditOverride, nodeMarks, OverrideMark } from "../components/Overrides";
import { DeleteGroup, GroupEditor } from "../components/GroupEditor";
import { ChainEditor, DeleteChain } from "../components/ChainEditor";
import { ServiceTags, UnlockNotes, useUnlock, type Unlock } from "../components/Unlock";

// Groups with more members than this get their own search and region filter.
const MANY = 12;

// Step is one choice on the way down nested groups: member m of group g.
type Step = { g: GroupState; m: string };

// Tree is what the member grids need to open groups inside groups.
type Tree = {
  groupByName: Map<string, GroupState>;
  nodeByName: Map<string, NodeInfo>;
  sorted: (members: string[]) => string[];
  pick: (path: Step[]) => void;
  unlock?: Unlock;
};

const groupLabel = (type: string) =>
  type === "url-test"
    ? "group.url-test"
    : type === "fallback"
      ? "group.fallback"
      : type === "load-balance"
        ? "group.load-balance"
        : type === "smart"
          ? "group.smart"
          : "group.select";

export default function Policies() {
  const { status, refresh, delays, runTest } = useApp();
  const toast = useToast();
  const { t } = useT();
  const { data: nodes, reload } = usePoll(api.nodes, 10000);
  const { data: groupConfig, reload: reloadConfig } = usePoll(api.groupConfig, 10000);
  const { data: chainList, reload: reloadChains } = usePoll(api.chains, 10000);
  // The chained line being edited ("new" for a new one) or removed.
  const [chainEdit, setChainEdit] = useState<Chain | "new">();
  const [chainDel, setChainDel] = useState<string>();
  // The group being edited ("new" for a new one) or deleted.
  const [editing, setEditing] = useState<ProfileGroup | "new">();
  const [deleting, setDeleting] = useState<string>();
  const [importing, setImporting] = useState(false);
  const [sharing, setSharing] = useState<string>();
  const [exporting, setExporting] = useState(false);
  const [override, setOverride] = useState<string>();
  const [q, setQ] = useState("");
  const [byLatency, setByLatency] = useState(false);
  const needle = q.trim().toLowerCase();
  // Why a fallback group is not on its first member: each member ahead of
  // the one in use, with the reason the core gives.
  const fallbackWhy = (g: GroupState) => {
    const ahead = g.members.slice(0, Math.max(0, g.members.indexOf(g.selected)));
    const reason = (r?: string) => {
      if (!r) return t("pol.backupUnknown");
      const check = /^health check failed: (.*)$/s.exec(r);
      if (check) return t("pol.downCheck", { err: check[1] });
      const fails = /^(\d+) connection failures in a row: (.*)$/s.exec(r);
      if (fails) return t("pol.downFailures", { n: fails[1], err: fails[2] });
      return r;
    };
    const lines = ahead.map((m) => t("pol.backupWhy", { name: m, reason: reason(g.unhealthy?.[m]) }));
    return [t("pol.backupUsing", { name: g.selected }), ...lines].join("\n");
  };
  const members = (g: GroupState) => sorted(needle ? g.members.filter((m) => m.toLowerCase().includes(needle)) : [...g.members]);
  const sorted = (list: string[]) => {
    let ms = [...list];
    if (byLatency) {
      const rank = (m: string) => {
        const d = delays[m];
        if (!d) return 1e9;
        return d.error ? 1e10 : (d.ms ?? 1e9);
      };
      ms = ms.sort((a, b) => rank(a) - rank(b));
    }
    return ms;
  };
  const groups = status?.groups ?? [];
  const nodeByName = new Map((nodes?.nodes ?? []).map((n) => [n.name, n]));
  const groupByName = new Map(groups.map((g) => [g.name, g]));
  // A group a subscription brings (rules_and_groups), as it uses it now.
  const subGroupOf = (name: string) => groupConfig?.subscription_groups?.find((x) => x.group.name === name);

  // pick chooses the last step's member, and has the groups above it use
  // the way to it: the innermost group first, so traffic never passes
  // through another of its lines on the way.
  const pick = async (path: Step[]) => {
    try {
      let changed = false;
      for (const { g, m } of [...path].reverse()) {
        if (g.type !== "select" || g.selected === m) continue;
        await api.select(g.name, m);
        changed = true;
      }
      if (changed) refresh();
    } catch (e) {
      toast.fail(e);
      refresh();
    }
  };
  // Proxy chains: a node may go via any node or group that does not lead
  // back to it (through group members or other chains). The daemon refuses
  // loops too; this keeps them out of the menu.
  // A chained line goes via its entry, so it counts here too.
  const via: Record<string, string> = { ...(status?.via ?? {}), ...Object.fromEntries((chainList?.chains ?? []).map((c) => [c.name, c.entry])) };
  const next = new Map<string, string[]>(groups.map((g) => [g.name, g.members]));
  const viaChoices = (name: string) => {
    const leadsTo = (from: string) => {
      const seen = new Set<string>();
      const stack = [from];
      while (stack.length) {
        const x = stack.pop()!;
        if (x === name) return true;
        if (seen.has(x)) continue;
        seen.add(x);
        stack.push(...(next.get(x) ?? []));
        if (x !== name && via[x]) stack.push(via[x]);
      }
      return false;
    };
    const all = [...(nodes?.nodes ?? []).map((n) => n.name), ...groups.map((g) => g.name)];
    return all.filter((v) => v !== name && !leadsTo(v));
  };
  const setVia = async (name: string, v: string) => {
    try {
      await api.setVia(name, v);
      toast.ok(v ? t("pol.viaSet", { name, via: v }) : t("pol.viaCleared", { name }));
      reload();
      refresh();
    } catch (e) {
      toast.fail(e);
    }
  };
  const testGroup = (g: GroupState) => {
    if (!status?.running) return toast.fail(t("pol.needStart"));
    runTest(g.members.filter((m) => m !== "DIRECT" && m !== "REJECT")).catch(toast.fail);
  };

  // Service checks for a group's lines (#316): the same checks, cache,
  // pacing and limit as the Lines page and `linker node unlock --group`;
  // results show as tags on the member rows. One check runs at a time.
  const unlockOn = !!status?.features?.unlock;
  const unl = useUnlock(unlockOn, !!status?.running);
  const [checking, setChecking] = useState<string>();
  // A group's lines: its nodes, and those of the groups in it, once each
  // (as the daemon expands --group).
  const linesOf = (g: GroupState) => {
    const byName = new Map(groups.map((x) => [x.name, x]));
    const out: string[] = [];
    const seen = new Set<string>();
    const walk = (x: GroupState) => {
      if (seen.has(x.name)) return;
      seen.add(x.name);
      for (const m of x.members) {
        const sub = byName.get(m);
        if (sub) walk(sub);
        else if (nodeByName.has(m) && !out.includes(m)) out.push(m);
      }
    };
    walk(g);
    return out;
  };
  const checkGroup = (g: GroupState) => {
    setChecking(g.name);
    unl.start(linesOf(g));
  };

  return (
    <>
      <PageHeader title={t("pol.title")} subtitle={t("pol.subtitle")}>
        <SearchToggle hotkey value={q} onChange={setQ} placeholder={t("pol.search")} />
        <button
          className={`btn-ghost shrink-0 whitespace-nowrap ${byLatency ? "border-accent text-accent" : ""}`}
          onClick={() => setByLatency((v) => !v)}
          aria-pressed={byLatency}
          title={t("pol.sort")}
        >
          <ArrowDownUp size={13} /> {t("pol.sort")}
        </button>
        <button className="btn-ghost shrink-0 whitespace-nowrap" disabled={!groupConfig} onClick={() => setEditing("new")}>
          <Plus size={14} /> {t("grp.new")}
        </button>
        <button className="btn-ghost shrink-0 whitespace-nowrap" onClick={() => setImporting(true)}>
          <Plus size={14} /> {t("pol.import")}
        </button>
      </PageHeader>
      <div className="flex-1 space-y-4 overflow-y-auto overflow-x-hidden px-10 pb-10">
        <HelperStaleNote />
        {unlockOn && <UnlockNotes u={unl} />}
        {groups.length === 0 && (
          <Empty icon={<Layers size={28} />} title={t("pol.empty")}>
            {t("pol.emptyBody")}
          </Empty>
        )}
        {groups
          .filter((g) => !needle || members(g).length > 0 || g.name.toLowerCase().includes(needle))
          .map((g) => (
            <GroupCard
              key={g.name}
              g={g}
              members={members(g)}
              fallbackWhy={fallbackWhy}
              tree={{ groupByName, sorted, pick, nodeByName, unlock: unlockOn ? unl : undefined }}
              onTest={() => testGroup(g)}
              unlock={
                unlockOn
                  ? { u: unl, mine: unl.running && checking === g.name, lines: linesOf(g).length, onCheck: () => checkGroup(g) }
                  : undefined
              }
              config={groupConfig?.groups.find((c) => c.name === g.name) ?? subGroupOf(g.name)?.group}
              onEdit={setEditing}
              onDelete={() => setDeleting(g.name)}
            />
          ))}

        {nodes && (nodes.nodes.length > 0 || (chainList?.chains.length ?? 0) > 0) && (
          <section className="card overflow-hidden" data-chains>
            <div className="flex items-center justify-between border-b border-line px-4 py-2.5">
              <h2 className="text-[14px] font-semibold">{t("chain.title")}</h2>
              <div className="flex items-center gap-3">
                {(chainList?.chains.length ?? 0) > 0 && <span className="text-[12px] text-muted">{chainList?.chains.length}</span>}
                <button className="btn-ghost h-7 px-2.5 text-[12px]" disabled={!chainList} onClick={() => setChainEdit("new")} data-chain-new>
                  <Plus size={13} />
                  {t("chain.new")}
                </button>
              </div>
            </div>
            {chainList && chainList.chains.length === 0 && <p className="px-4 py-3 text-[12px] text-muted">{t("chain.empty")}</p>}
            {chainList && chainList.chains.length > 0 && (
              <ul>
                {chainList.chains.map((c) => (
                  <li key={c.name} className="group flex items-center gap-3 border-b border-line/60 px-4 py-2 text-[13px] last:border-0" data-chain={c.name}>
                    <Link2 size={14} className="shrink-0 text-muted" />
                    <div className="min-w-0 flex-1">
                      <div className="flex min-w-0 items-center gap-2">
                        <span className="truncate font-medium" title={c.name}>
                          {c.name}
                        </span>
                        {c.missing && (
                          <span className="shrink-0 rounded bg-bad/15 px-1.5 py-px text-[11px] text-bad" title={t(c.why === "wireguard" ? "chain.wireguard" : "chain.missing", { name: c.missing })} data-chain-missing>
                            {t("chain.unavailable")}
                          </span>
                        )}
                      </div>
                      {c.named && (
                        <div className="truncate text-[12px] text-muted" dir="auto">
                          {c.entry} → {c.exit}
                        </div>
                      )}
                    </div>
                    <button
                      className="btn-icon opacity-0 focus:opacity-100 group-hover:opacity-100"
                      aria-label={t("chain.edit", { name: c.name })}
                      title={t("chain.edit", { name: c.name })}
                      onClick={() => setChainEdit(c)}
                      data-chain-edit
                    >
                      <Pencil size={13} />
                    </button>
                    <button
                      className="btn-icon opacity-0 focus:opacity-100 group-hover:opacity-100"
                      aria-label={t("chain.delete", { name: c.name })}
                      title={t("chain.delete", { name: c.name })}
                      onClick={() => setChainDel(c.name)}
                      data-chain-delete-button
                    >
                      <Trash2 size={13} />
                    </button>
                  </li>
                ))}
              </ul>
            )}
          </section>
        )}

        {nodes && nodes.nodes.length > 0 && (
          <section className="card overflow-hidden" data-all-nodes>
            <div className="flex items-center justify-between border-b border-line px-4 py-2.5">
              <h2 className="text-[14px] font-semibold">{t("pol.allNodes")}</h2>
              <div className="flex items-center gap-3">
                <span className="text-[12px] text-muted">{nodes.nodes.length}</span>
                <button className="btn-ghost h-7 px-2.5 text-[12px]" onClick={() => setExporting(true)}>
                  <Download size={13} />
                  {t("export.action")}
                </button>
              </div>
            </div>
            <table className="w-full text-[13px]">
              <tbody>
                {nodes.nodes.map((n) => (
                  <tr key={n.name} className="group border-b border-line/60 last:border-0">
                    <td className="px-4 py-2 font-medium">
                      <CellText text={n.name} keep="before:max-w-[11rem] max-[1099px]:before:max-w-[9rem]" />
                    </td>
                    <td className="px-2 py-2 text-muted max-[1000px]:hidden">{n.type}</td>
                    <td className="selectable px-2 py-2 font-mono text-[12px] text-muted max-[1000px]:hidden">
                      <CellText text={`${n.server}:${n.port}`} keep="before:max-w-[2rem]" />
                    </td>
                    <td className="whitespace-nowrap px-2 py-2 text-[12px] text-muted">
                      {/* In a narrow window marks go below the source: beside
                          it they would take the room of the node's name. */}
                      <div className="flex min-w-0 flex-wrap items-center gap-1.5 max-[1200px]:flex-col max-[1200px]:flex-nowrap max-[1200px]:items-start">
                        <CellText
                          text={
                            n.source === "profile"
                              ? t("pol.src.profile")
                              : n.source === "chain"
                                ? t("pol.src.chain")
                                : n.source.startsWith("subscription:")
                                ? t("pol.src.sub", { name: n.source.slice("subscription:".length) })
                                : n.source === "subscription"
                                  ? t("pol.src.subAny")
                                  : n.source
                          }
                          keep="before:max-w-[5rem]"
                        />
                        {nodeMarks(n, t).map((m) => (
                          <span key={m.text} className={`${shrinkable} max-w-full`}>
                            <OverrideMark text={m.text} title={m.title} onOpen={() => setOverride(m.name)} />
                          </span>
                        ))}
                      </div>
                    </td>
                    <td className="px-2 py-1.5">
                      {n.chain ? (
                        // A chain's hop is the chain itself: change it in its card.
                        <span className="block truncate px-2 text-[12px] text-muted" title={`${n.chain.entry} → ${n.chain.exit}`} data-chain-via>
                          {t("pol.via")}: {n.chain.entry}
                        </span>
                      ) : (
                        <ViaSelect
                          name={n.name}
                          value={n.via ?? ""}
                          choices={viaChoices}
                          onChange={(v) => setVia(n.name, v)}
                        />
                      )}
                    </td>
                    <td className="w-20 whitespace-nowrap px-2 py-2 text-end">
                      {!n.chain && (
                        <button
                          className="btn-icon opacity-0 focus:opacity-100 group-hover:opacity-100"
                          aria-label={t("share.action", { name: n.name })}
                          title={t("share.action", { name: n.name })}
                          onClick={() => setSharing(n.name)}
                        >
                          <Share2 size={13} />
                        </button>
                      )}
                      {n.source === "profile" && !n.added_by && (
                        <button
                          className="btn-icon opacity-0 group-hover:opacity-100"
                          aria-label={t("loc.del.one", { name: n.name })}
                          title={t("loc.del.one", { name: n.name })}
                          onClick={async () => {
                            try {
                              toast.ok(changeText(await api.removeNodes([n.name]), t));
                              reload();
                              refresh();
                            } catch (e) {
                              toast.fail(e);
                            }
                          }}
                        >
                          <Trash2 size={13} />
                        </button>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </section>
        )}
      </div>
      {sharing && <ShareDialog name={sharing} onClose={() => setSharing(undefined)} />}
      {exporting && <ExportDialog onClose={() => setExporting(false)} />}
      {override && <EditOverride name={override} onClose={() => setOverride(undefined)} onSaved={() => (reload(), refresh())} />}
      {editing && groupConfig && (
        <GroupEditor
          group={editing === "new" ? undefined : editing}
          config={groupConfig}
          lines={(nodes?.nodes ?? []).map((n) => n.name)}
          groups={groups.map((g) => g.name)}
          fromSub={editing === "new" ? undefined : subGroupOf(editing.name)?.subscription}
          onClose={() => setEditing(undefined)}
          onDone={() => {
            setEditing(undefined);
            reloadConfig();
            refresh();
          }}
        />
      )}
      {chainEdit && (
        <ChainEditor
          chain={chainEdit === "new" ? undefined : chainEdit}
          entries={viaChoices(chainEdit === "new" ? "" : chainEdit.name)}
          exits={(nodes?.nodes ?? []).filter((n) => !n.chain && n.type !== "wireguard").map((n) => n.name)}
          onClose={() => setChainEdit(undefined)}
          onDone={() => {
            setChainEdit(undefined);
            reloadChains();
            reload();
            refresh();
          }}
        />
      )}
      {chainDel && (
        <DeleteChain
          name={chainDel}
          onClose={() => setChainDel(undefined)}
          onDone={() => {
            setChainDel(undefined);
            reloadChains();
            reload();
            reloadConfig();
            refresh();
          }}
        />
      )}
      {deleting && (
        <DeleteGroup
          name={deleting}
          sub={subGroupOf(deleting)?.subscription ?? groupConfig?.detached?.[deleting]}
          reattach={!!groupConfig?.detached?.[deleting]}
          onClose={() => setDeleting(undefined)}
          onDone={() => {
            setDeleting(undefined);
            reloadConfig();
            refresh();
          }}
        />
      )}
      {importing && (
        <ImportDialog
          onClose={() => setImporting(false)}
          onDone={() => {
            setImporting(false);
            reload();
            refresh();
          }}
        />
      )}
    </>
  );
}

// shrinkable lets a table column be narrower than the one-line text in it.
// A cell's text on one line otherwise sets the column's smallest width, and
// a long one pushes the columns after it out of the card. This asks for the
// text's full width, so a table with room looks the same, but needs none.
const shrinkable = "grid grid-cols-[minmax(0,max-content)]";

// CellText is a cell's text on one line, cut with an ellipsis when the
// table is short of room; the full text is its title. keep is the width
// (before:max-w-…) a longer text never goes below: an invisible copy of no
// height holds it, so a short text is never cut for a long one beside it.
function CellText({ text, keep }: { text: string; keep: string }) {
  return (
    <span
      className={`block min-w-0 max-w-full before:block before:h-0 before:overflow-hidden before:whitespace-nowrap before:content-[attr(data-text)] ${keep}`}
      data-text={text}
      title={text}
    >
      <span className={shrinkable}>
        <span dir="auto" className="truncate">{text}</span>
      </span>
    </span>
  );
}

// ViaSelect is a line's "via" menu. Its choices are every line and group
// that does not lead back to it, so a page of N lines would hold N×N
// options, each found by walking the groups: with hundreds of lines that
// froze the window for seconds whenever the page drew. The choices are
// listed only once the menu is pointed at or focused. Its width is fixed:
// a select is as wide as its widest option, so rows pointed at grew and
// the rest stayed narrow (#602).
function ViaSelect({ name, value, choices, onChange }: { name: string; value: string; choices: (name: string) => string[]; onChange: (v: string) => void }) {
  const { t } = useT();
  const [open, setOpen] = useState(false);
  const list = open ? choices(name) : value ? [value] : [];
  return (
    <select
      className={`field h-7 w-44 max-w-full py-0 text-[12px] ${value ? "" : "text-muted"}`}
      value={value}
      onChange={(e) => onChange(e.target.value)}
      onMouseEnter={() => setOpen(true)}
      onFocus={() => setOpen(true)}
      onPointerDown={() => setOpen(true)}
      aria-label={`${t("pol.via")}: ${name}`}
      title={t("pol.viaHint")}
    >
      <option value="">
        {t("pol.via")}: {t("pol.viaDirect")}
      </option>
      {list.map((v) => (
        <option key={v} value={v}>
          {t("pol.via")}: {v}
        </option>
      ))}
    </select>
  );
}

// A member's score, said plainly: why it is down first; no percentage
// from too few results; no average time when nothing worked.
const scoreDetail = (g: GroupState, m: string, t: T) => {
  const sc = g.scores?.[m];
  if (!sc || sc.samples === 0) return t("pol.scoreDetailNone");
  const lines: string[] = [];
  if (sc.down && sc.down_reason === "failures") lines.push(t("pol.detailDownFailures", { n: sc.failures ?? 0 }));
  else if (sc.down && sc.down_reason === "check") lines.push(t("pol.detailDownCheck"));
  lines.push(t("pol.detailScore", { score: sc.score }));
  lines.push(sc.few ? t("pol.detailFew") : t("pol.detailRate", { rate: Math.round(sc.success_rate * 100) }));
  lines.push(sc.latency_ms ? t("pol.detailMs", { ms: sc.latency_ms }) : t("pol.detailNoMs"));
  lines.push(t("pol.detailResults", { n: sc.samples }));
  return lines.join("\n");
};
const scoreBadge = (g: GroupState, m: string, t: T) => {
  const sc = g.scores?.[m];
  if (!sc || sc.samples === 0) return t("pol.scoreUntested");
  if (sc.down && sc.down_reason === "failures") return t("pol.scoreDownFailures", { n: sc.failures ?? 0 });
  if (sc.down && sc.down_reason === "check") return t("pol.scoreDownCheck");
  if (sc.down) return t("pol.scoreDown");
  if (sc.few) return t("pol.scoreFew");
  return t("pol.score", { n: sc.score });
};

// MemberGrid is a group's members. A member that is a group itself opens
// in place, below its row, as deep as groups go; choosing a member there
// switches the groups above it too (Tree.pick), so traffic really takes it.
function MemberGrid({ g, shown, path, tree, long }: { g: GroupState; shown: string[]; path: Step[]; tree: Tree; long?: boolean }) {
  const { delays, testing } = useApp();
  const { t, lang } = useT();
  // The one member group open here, remembered for each place in the tree.
  const [open, setOpen] = useStored(`linker.pol.open.${[...path.map((s) => s.g.name), g.name].join("/")}`, "");
  return (
    <div
      // dense: members after an opened one fill its row, above the panel.
      className="grid grid-flow-row-dense gap-2 sm:grid-cols-2 lg:grid-cols-3 2xl:grid-cols-4"
      style={long && !open ? { contentVisibility: "auto", containIntrinsicSize: `auto ${Math.ceil(shown.length / 3) * 56}px` } : undefined}
    >
      {shown.map((m) => {
        const n = tree.nodeByName.get(m);
        const sub = tree.groupByName.get(m);
        const isOpen = !!sub && open === m;
        // A load balancer has no one choice: each connection picks.
        const on = g.type !== "load-balance" && m === g.selected;
        const sc = g.scores?.[m];
        const here = [...path, { g, m }];
        const subNow = sub && sub.type !== "load-balance" ? sub.now || sub.selected : "";
        return (
          <Fragment key={m}>
            <div className="relative min-w-0">
              <button
                data-member={m}
                aria-current={on || undefined}
                onClick={() => {
                  if (sub) setOpen(m);
                  tree.pick(here);
                }}
                disabled={g.type !== "select"}
                title={g.scores ? scoreDetail(g, m, t) : undefined}
                className={`group relative flex h-full w-full min-w-0 items-center gap-2.5 overflow-hidden rounded-lg border py-2 ps-3 text-start transition-all active:scale-[0.99] disabled:cursor-default ${sub ? "pe-10" : "pe-3"} ${
                  on ? `border-accent shadow-[0_0_0_0.5px_rgb(var(--accent))] ${currentTint}` : "border-line hover:border-fg/20 hover:bg-fg/[0.02]"
                }`}
              >
                {on && currentBar}
                <div className="min-w-0 flex-1">
                  <div className="flex min-w-0 items-center gap-1.5">
                    <span dir="auto" className="truncate font-medium" title={m}>
                      {m}
                    </span>
                    {g.scores && (
                      <span
                        className={`ms-auto shrink-0 rounded px-1.5 py-px text-[10px] font-medium tabular-nums ${
                          sc?.down ? "bg-bad/15 text-bad" : !sc || sc.samples === 0 || sc.few ? "bg-fg/5 text-muted" : "bg-accent/10 text-accent-ink"
                        }`}
                        data-score
                      >
                        {scoreBadge(g, m, t)}
                      </span>
                    )}
                  </div>
                  {/* The tag is on this line, so the name keeps its width. */}
                  <div className="flex min-w-0 items-center gap-1.5 text-[11px] text-muted">
                    {on && <CurrentTag>{t("loc.current")}</CurrentTag>}
                    <span className="truncate">
                    {n
                      ? `${n.type}${n.transport ? ` · ${n.transport.type}` : ""}${n.tls?.reality ? " · reality" : ""}`
                      : m === "DIRECT" || m === "REJECT"
                        ? t("pol.builtin")
                        : subNow
                          ? `${dir(lang) === "rtl" ? "←" : "→"} ${subNow}`
                          : t("pol.group")}
                    </span>
                  </div>
                  {n && tree.unlock && <ServiceTags results={tree.unlock.data?.results?.[m]} targets={tree.unlock.data?.targets ?? []} />}
                </div>
                {testing.has(m) ? <Loader2 size={12} className="animate-spin text-muted" aria-label={t("loc.testing")} /> : <DelayCell d={delays[m]} className="text-[11px]" />}
              </button>
              {sub && (
                <button
                  className="btn-icon absolute end-1.5 top-1/2 -translate-y-1/2"
                  aria-expanded={isOpen}
                  aria-label={t(isOpen ? "pol.closeGroup" : "pol.openGroup", { name: m })}
                  title={t(isOpen ? "pol.closeGroup" : "pol.openGroup", { name: m })}
                  onClick={() => setOpen(isOpen ? "" : m)}
                  data-open-group={m}
                >
                  <ChevronDown size={15} className={`transition-transform ${isOpen ? "rotate-180" : ""}`} />
                </button>
              )}
            </div>
            {isOpen && (
              <div className="col-span-full rounded-lg border border-line bg-fg/[0.02] p-3" data-nested={m}>
                <p className="mb-2 truncate text-[12px] text-muted">
                  <span className="font-medium text-fg">{[...here.map((s) => s.m)].join(" › ")}</span>
                  {" · "}
                  {t(groupLabel(sub.type))}
                  {" · "}
                  {t("pol.members", { n: sub.members.length })}
                </p>
                <MemberGrid g={sub} shown={tree.sorted(sub.members)} path={here} tree={tree} long={sub.members.length > MANY} />
              </div>
            )}
          </Fragment>
        );
      })}
    </div>
  );
}

// GroupCard is one policy group: its current member (with the real exit
// for nested groups), and its members; a group with many members gets its
// own search and region filter, remembered per group.
function GroupCard({
  g,
  members,
  tree,
  fallbackWhy,
  onTest,
  unlock,
  config,
  onEdit,
  onDelete,
}: {
  g: GroupState;
  members: string[];
  tree: Tree;
  fallbackWhy: (g: GroupState) => string;
  onTest: () => void;
  // Service checks, where this Linker has them: the page's checks, whether
  // the one running is this group's, how many lines it would check.
  unlock?: { u: Unlock; mine: boolean; lines: number; onCheck: () => void };
  // The group as the profile writes it; absent for groups overrides add
  // and per-app groups, which are not edited here.
  config?: ProfileGroup;
  onEdit: (g: ProfileGroup) => void;
  onDelete: () => void;
}) {
  const { status, regions } = useApp();
  const { t, lang } = useT();
  const [foldedS, setFolded] = useStored(`linker.pol.fold.${g.name}`, "");
  const folded = foldedS === "1";
  const many = g.members.length > MANY;
  const [q, setQ] = useStored(`linker.pol.q.${g.name}`, "");
  const qd = useDebounced(q).trim().toLowerCase();
  const [region, setRegion] = useStored(`linker.pol.region.${g.name}`, "all");
  const isGroup = (m: string) => status?.groups?.some((x) => x.name === m);
  const placeOfMember = (m: string) => (m === "DIRECT" || m === "REJECT" || isGroup(m) ? undefined : placeOf(m, lang, regions[m]?.country, regions[m]?.city));
  const searched =
    many && qd ? members.filter((m) => `${m} ${status?.nicknames?.[m] ?? ""} ${placeOfMember(m)?.place ?? ""}`.toLowerCase().includes(qd)) : members;
  const regionCounts = count(searched, (m) => placeOfMember(m)?.code || "?");
  const regionOptions = [...regionCounts.entries()]
    .sort((a, b) => (a[0] === "?" ? 1 : 0) - (b[0] === "?" ? 1 : 0) || b[1] - a[1])
    .map(([k, n]) => ({
      key: k,
      label:
        k === "?" ? (
          t("pol.otherMembers")
        ) : (
          <>
            <Flag code={k} size={14} />
            {countryName(k, lang)}
          </>
        ),
      count: n,
    }));
  const regionOn = region !== "all" && regionCounts.has(region) ? region : "all";
  const shown = many && regionOn !== "all" ? searched.filter((m) => (placeOfMember(m)?.code || "?") === regionOn) : searched;
  // A load balancer has no one choice: each connection picks.
  const current = g.type !== "load-balance" ? g.selected : undefined;
  const exit = current && g.now && g.now !== current ? g.now : undefined;
  // Why a smart group last moved: the core's reason is English, so it is
  // worded again from its parts.
  const switchWhy = () => {
    const sw = g.last_switch;
    if (!sw) return "";
    if (!sw.from) return / was fastest in a speed test/.test(sw.reason) ? t("pol.switchSpeedTest", { to: sw.to }) : /first to connect/.test(sw.reason) ? t("pol.firstConnect") : t("pol.firstHealth");
    if (/ was fastest in a speed test/.test(sw.reason)) return t("pol.switchSpeedTest", { to: sw.to });
    if (/is not tested yet/.test(sw.reason)) return t("pol.switchTested", { from: sw.from, to: sw.to });
    if (!sw.failover) return t("pol.switchBetter", { from: sw.from, to: sw.to });
    const fails = /is down \((\d+) connection failures in a row\)/.exec(sw.reason);
    if (fails) return t("pol.switchDownFailures", { from: sw.from, n: fails[1] });
    if (/is down \(health check failed\)/.test(sw.reason)) return t("pol.switchDownCheck", { from: sw.from });
    return t("pol.switchDown", { from: sw.from });
  };
  return (
    <section className="card p-4" data-group={g.name}>
      <div className={`flex flex-wrap items-start gap-x-3 gap-y-2 ${folded ? "" : "mb-3"}`}>
        <button
          className="btn-icon -ms-1.5 -mt-0.5"
          aria-expanded={!folded}
          aria-label={t(folded ? "pol.unfold" : "pol.fold", { name: g.name })}
          title={t(folded ? "pol.unfold" : "pol.fold", { name: g.name })}
          onClick={() => setFolded(folded ? "" : "1")}
          data-fold
        >
          <ChevronDown size={15} className={`transition-transform ${folded ? "-rotate-90" : ""}`} />
        </button>
        <div className="min-w-[9rem] flex-1">
          <div className="flex min-w-0 flex-wrap items-center gap-2">
            <h2 className="text-[14px] font-semibold">{g.name}</h2>
            <span className="rounded bg-fg/5 px-1.5 py-px text-[10px] text-muted">
              {t(groupLabel(g.type))}
              {g.type === "load-balance" && ` · ${t(g.strategy === "consistent-hashing" ? "group.consistent-hashing" : "group.round-robin")}`}
            </span>
            <span className="text-[12px] text-muted">{t("pol.members", { n: g.members.length })}</span>
            {g.subscription && (
              <span className="rounded bg-accent/15 px-1.5 py-px text-[10px] text-accent-ink" title={t("pol.fromSubHint", { name: g.subscription })} data-group-sub>
                {t("pol.fromSub", { name: g.subscription })}
              </span>
            )}
            {g.detached && (
              <span className="rounded bg-fg/5 px-1.5 py-px text-[10px] text-muted" title={t("pol.detachedHint", { name: g.detached })} data-group-detached>
                {t("pol.detached", { name: g.detached })}
              </span>
            )}
            {g.type === "fallback" && g.selected && g.members.length > 0 && g.selected !== g.members[0] && (
              <span className="group/backup relative" tabIndex={0} aria-label={`${t("pol.onBackup")}: ${fallbackWhy(g)}`}>
                <span className="cursor-help rounded bg-warn/15 px-1.5 py-px text-[10px] font-medium text-warn">{t("pol.onBackup")}</span>
                <span
                  role="tooltip"
                  className="pointer-events-none absolute start-0 top-full z-20 mt-1.5 floating hidden w-72 whitespace-pre-line rounded-lg px-3 py-2 text-[12px] leading-relaxed text-fg group-hover/backup:block group-focus/backup:block"
                >
                  {fallbackWhy(g)}
                </span>
              </span>
            )}
          </div>
          {current && (
            // What the group uses now, as a quiet line; the member itself is
            // marked in the grid.
            <p className="mt-1 truncate text-[12px] text-muted" title={exit ? chain(lang, [current, exit]) : current} data-group-current>
              {t("pol.using", { name: exit ? chain(lang, [current, exit]) : current })}
            </p>
          )}
        </div>
        <div className="flex shrink-0 items-center gap-1">
          {config && (
            <>
              <button className="btn-icon" aria-label={t("grp.editName", { name: g.name })} title={t("grp.edit")} onClick={() => onEdit(config)}>
                <Pencil size={13} />
              </button>
              {g.detached ? (
                <button className="btn-icon" aria-label={t("grp.reattachName", { name: g.name })} title={t("grp.reattach")} onClick={onDelete} data-group-reattach>
                  <RotateCcw size={13} />
                </button>
              ) : (
                <button className="btn-icon" aria-label={t("grp.deleteName", { name: g.name })} title={t("grp.delete")} onClick={onDelete}>
                  <Trash2 size={13} />
                </button>
              )}
            </>
          )}
          <button className="btn-ghost ms-1" onClick={onTest}>
            <Zap size={13} /> {t("pol.test")}
          </button>
          {unlock &&
            (unlock.mine ? (
              <button className="btn-ghost" onClick={unlock.u.stop} disabled={unlock.u.stopping} data-unlock-stop>
                {unlock.u.stopping ? <Loader2 size={13} className="animate-spin" /> : <Square size={11} />} {t("unl.stop")}
              </button>
            ) : (
              <button
                className="btn-ghost"
                onClick={unlock.onCheck}
                // One check at a time; a group without lines has nothing to check.
                disabled={unlock.u.running || unlock.lines === 0 || !status?.running}
                title={status?.running ? t("pol.checkHint", { n: unlock.lines }) : t("unl.off")}
                data-unlock-check
              >
                <ScanSearch size={13} /> {t("unl.check")}
              </button>
            ))}
        </div>
      </div>
      {g.last_switch && (
        <p className="-mt-1.5 mb-3 truncate text-[12px] text-muted" title={g.last_switch.reason} data-group-switch>
          {t(g.last_switch.from ? "pol.lastSwitch" : "pol.firstPick", {
            time: new Date(g.last_switch.at).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" }),
            from: g.last_switch.from,
            to: g.last_switch.to,
          })}
          {" · "}
          {switchWhy()}
        </p>
      )}
      {!!g.site_moves && (
        <p className="-mt-1.5 mb-3 truncate text-[12px] text-muted" data-site-moves>
          {t("pol.siteMoves", { n: g.site_moves })}
        </p>
      )}
      {many && !folded && (
        <div className="mb-3 space-y-2">
          <div className="flex items-center gap-2">
            {regionOptions.length > 1 ? (
              <FilterChips fit max={5} label={t("loc.filterRegion")} value={regionOn} onChange={setRegion} options={regionOptions} />
            ) : (
              <div className="flex-1" />
            )}
            <SearchToggle value={q} onChange={setQ} placeholder={t("pol.searchGroup", { group: g.name })} />
          </div>
          <FilterSummary
            active={qd !== "" || regionOn !== "all"}
            onClear={() => (setQ(""), setRegion("all"))}
            text={t("pol.shown", { n: shown.length, total: members.length })}
          />
        </div>
      )}
      {!folded && <MemberGrid g={g} shown={shown} path={[]} tree={tree} long={many} />}
    </section>
  );
}
