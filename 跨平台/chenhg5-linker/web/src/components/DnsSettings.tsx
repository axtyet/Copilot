import { useState } from "react";
import { ChevronDown, ChevronRight, Plus, Search, X } from "lucide-react";
import { api, type DNSPolicy, type DNSQueryResult, type Settings } from "../api";
import { useT, type Key, type T } from "../i18n";
import { Segmented, useToast } from "./ui";

type Save = (patch: Partial<Settings>) => Promise<boolean>;

// Collapsible is a settings row whose list opens below it: hosts and
// per-domain lists can be long, so they start closed and show a count.
function Collapsible({ title, hint, count, children }: { title: string; hint: React.ReactNode; count: number; children: React.ReactNode }) {
  const { t } = useT();
  const [open, setOpen] = useState(false);
  return (
    <div className="border-b border-line/60 last:border-0">
      <button
        className="flex w-full items-center justify-between gap-6 px-5 py-3.5 text-start hover:bg-fg/[0.02]"
        onClick={() => setOpen(!open)}
        aria-expanded={open}
      >
        <div className="min-w-0">
          <div className="font-medium">{title}</div>
          <div className="mt-0.5 text-[12px] text-muted">{hint}</div>
        </div>
        <div className="flex shrink-0 items-center gap-1.5 text-[12px] text-muted">
          {t("set.dns.count", { n: count })}
          {open ? <ChevronDown size={15} /> : <ChevronRight size={15} />}
        </div>
      </button>
      {open && <div className="px-5 pb-4">{children}</div>}
    </div>
  );
}

// Pairs edits a list of two-column entries: existing ones with a remove
// button, and a row to add one. Network policies' hosts use it too.
export function Pairs({
  rows,
  heads,
  labels = heads,
  placeholders,
  busy,
  onRemove,
  onAdd,
}: {
  rows: [string, string][];
  heads: [string, string];
  labels?: [string, string]; // the inputs' names, when the heads alone are ambiguous
  placeholders: [string, string];
  busy: boolean;
  onRemove: (i: number) => void;
  onAdd: (a: string, b: string) => Promise<boolean>;
}) {
  const { t } = useT();
  const [a, setA] = useState("");
  const [b, setB] = useState("");
  const add = async () => {
    if (!a.trim() || !b.trim()) return;
    if (await onAdd(a.trim(), b.trim())) {
      setA("");
      setB("");
    }
  };
  return (
    <div className="overflow-hidden rounded-lg border border-line">
      <div className="grid grid-cols-[minmax(0,1fr)_minmax(0,1fr)_2rem] gap-3 border-b border-line bg-fg/[0.03] px-3 py-1.5 text-[11px] font-medium uppercase tracking-wide text-muted">
        <div>{heads[0]}</div>
        <div>{heads[1]}</div>
        <div />
      </div>
      {rows.map(([x, y], i) => (
        <div key={x + i} className="grid grid-cols-[minmax(0,1fr)_minmax(0,1fr)_2rem] items-center gap-3 border-b border-line/60 px-3 py-1.5 font-mono text-[12px]">
          <div className="truncate" title={x}>{x}</div>
          <div className="truncate text-muted" title={y}>{y}</div>
          <button className="btn-icon h-7 w-7" disabled={busy} onClick={() => onRemove(i)} aria-label={t("set.dns.remove", { name: x })} title={t("set.dns.remove", { name: x })}>
            <X size={13} />
          </button>
        </div>
      ))}
      <div className="grid grid-cols-[minmax(0,1fr)_minmax(0,1fr)_2rem] items-center gap-3 px-3 py-2">
        <input className="field w-full font-mono text-[12px]" value={a} placeholder={placeholders[0]} aria-label={labels[0]} spellCheck={false}
          onChange={(e) => setA(e.target.value)} onKeyDown={(e) => e.key === "Enter" && add()} />
        <input className="field w-full font-mono text-[12px]" value={b} placeholder={placeholders[1]} aria-label={labels[1]} spellCheck={false}
          onChange={(e) => setB(e.target.value)} onKeyDown={(e) => e.key === "Enter" && add()} />
        <button className="btn-icon h-7 w-7" disabled={busy || !a.trim() || !b.trim()} onClick={add} aria-label={t("set.dns.add")} title={t("set.dns.add")}>
          <Plus size={14} />
        </button>
      </div>
    </div>
  );
}

// hostValue splits a hosts entry's addresses: commas or spaces.
export const hostValue = (v: string) => v.split(/[,\s]+/).filter(Boolean);

export function DnsHosts({ s, save, busy }: { s: Settings; save: Save; busy: boolean }) {
  const { t } = useT();
  const hosts = s.dns_hosts ?? {};
  const names = Object.keys(hosts).sort();
  const rows = names.map((n): [string, string] => [n, hosts[n].join(", ")]);
  return (
    <Collapsible title={t("set.dns.hosts")} hint={t("set.dns.hosts.hint")} count={names.length}>
      <Pairs
        rows={rows}
        heads={[t("set.dns.name"), t("set.dns.value")]}
        placeholders={["router.lan", "192.168.1.1"]}
        busy={busy}
        onRemove={(i) => {
          const next = { ...hosts };
          delete next[names[i]];
          save({ dns_hosts: next });
        }}
        onAdd={(name, value) => save({ dns_hosts: { ...hosts, [name.toLowerCase()]: hostValue(value) } })}
      />
    </Collapsible>
  );
}

export function DnsPolicyList({ s, save, busy }: { s: Settings; save: Save; busy: boolean }) {
  const { t } = useT();
  const pol: DNSPolicy[] = s.dns_policy ?? [];
  return (
    <Collapsible title={t("set.dns.policy")} hint={t("set.dns.policy.hint")} count={pol.length}>
      <Pairs
        rows={pol.map((p): [string, string] => [p.match, p.server])}
        heads={[t("set.dns.match"), t("set.dns.server")]}
        placeholders={["corp.example.com", "10.0.0.53"]}
        busy={busy}
        onRemove={(i) => save({ dns_policy: pol.filter((_, j) => j !== i) })}
        onAdd={(match, server) => save({ dns_policy: [...pol, { match, server }] })}
      />
    </Collapsible>
  );
}

// dnsReason translates the explanation's reason code, falling back to
// the English text for codes this app does not know yet.
function dnsReason(t: T, res: DNSQueryResult): string {
  const key = `set.dns.reason.${res.reason_code}` as Key;
  const args: Record<string, string> = { ...res.reason_args };
  if (args.server === "direct" || args.server === "remote") args.server = t(`set.dns.server.${args.server}` as Key);
  const text = t(key, args);
  if (!res.reason_code || text === key) return res.reason; // the English text already notes an alias and a network policy
  const notes = [text];
  if (res.alias && res.reason_code !== "alias") notes.push(t("set.dns.reason.aliasNote", { alias: res.alias }));
  if (res.network_policy) notes.push(t("set.dns.reason.policyNote", { name: res.network_policy }));
  return notes.join(" · ");
}

// DnsLookup asks Linker how it would resolve a name: which server, why,
// the answer, and whether it is a fake IP.
export function DnsLookup() {
  const { t } = useT();
  const toast = useToast();
  const [name, setName] = useState("");
  const [type, setType] = useState<"A" | "AAAA">("A");
  const [res, setRes] = useState<DNSQueryResult>();
  const [busy, setBusy] = useState(false);
  const run = async () => {
    if (!name.trim()) return;
    setBusy(true);
    try {
      setRes(await api.dnsQuery(name.trim(), type));
    } catch (e) {
      toast.fail(e);
    } finally {
      setBusy(false);
    }
  };
  const server = res ? [res.server, res.address && res.address !== res.server ? `(${res.address})` : "", res.via ? `${t("set.dns.via")} ${res.via}` : ""].filter(Boolean).join(" ") : "";
  const answers = res?.live ? res.answers?.map((a) => a.data) ?? [] : res?.hosts ?? [];
  return (
    <div className="px-5 py-3.5">
      <div className="flex flex-wrap items-center justify-between gap-x-6 gap-y-2">
        <div className="min-w-0">
          <div className="font-medium">{t("set.dns.lookup")}</div>
          <div className="mt-0.5 text-[12px] text-muted">{t("set.dns.lookup.hint")}</div>
        </div>
        <div className="flex shrink-0 items-center gap-2">
          <input className="field w-56 font-mono text-[12px]" value={name} placeholder="example.com" aria-label={t("set.dns.lookup")} spellCheck={false}
            onChange={(e) => setName(e.target.value)} onKeyDown={(e) => e.key === "Enter" && run()} />
          <Segmented value={type} options={[{ value: "A", label: "A" }, { value: "AAAA", label: "AAAA" }]} onChange={setType} />
          <button className="btn-ghost" disabled={busy || !name.trim()} onClick={run}>
            <Search size={14} />
            {t("set.dns.query")}
          </button>
        </div>
      </div>
      {res && (
        <dl className="mt-3 grid grid-cols-[auto_minmax(0,1fr)] gap-x-4 gap-y-1.5 rounded-lg bg-fg/[0.04] px-4 py-3 text-[12px]">
          <dt className="text-muted">{t("set.dns.server")}</dt>
          <dd className="break-all font-mono">{server}</dd>
          <dt className="text-muted">{t("set.dns.answer")}</dt>
          <dd className="flex flex-wrap items-center gap-2 font-mono">
            {answers.length ? answers.join(", ") : res.live ? `— (${res.rcode})` : "—"}
            {res.fake_ip && <span className="rounded bg-accent/15 px-1.5 py-0.5 font-sans text-[11px] font-medium text-accent-ink">{t("set.dns.fake")}</span>}
          </dd>
          <dt className="text-muted">{t("set.dns.why")}</dt>
          <dd>{dnsReason(t, res)}</dd>
          {res.live_error && (
            <>
              <dt />
              <dd className="text-muted">{res.live_error}</dd>
            </>
          )}
          {res.uncertain?.length ? (
            <>
              <dt />
              <dd className="text-muted">{t("set.dns.uncertain", { list: res.uncertain.join("; ") })}</dd>
            </>
          ) : null}
        </dl>
      )}
    </div>
  );
}
