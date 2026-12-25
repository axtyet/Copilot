import { reasonText } from "../errors";
import { useState } from "react";
import { Layers, Link, Loader2, Plus, QrCode, RefreshCw, Rss, SlidersHorizontal, Trash2 } from "lucide-react";
import { OverridesDialog, OverridesLink, SCOPE_ALL, subScope, useUndoToast } from "../components/Overrides";
import { api, type Change, type Subscription } from "../api";
import { useApp } from "../state";
import { Empty, Modal, PageHeader, PageLoad, usePoll, useToast } from "../components/ui";
import { AddSubscriptionDialog } from "../components/dialogs";
import { PlanBar } from "../components/SubPlan";
import { SubscriptionEditor } from "../components/SubscriptionEditor";
import { useT, type T } from "../i18n";
import { copyText } from "../clipboard";
import { subsChanged } from "../subs";
import { SubscriptionQR } from "../components/SubscriptionQR";

function ago(t: T, iso?: string) {
  if (!iso) return t("sub.never");
  const s = (Date.now() - new Date(iso).getTime()) / 1000;
  if (s < 60) return t("sub.justNow");
  if (s < 3600) return t("sub.min", { n: Math.floor(s / 60) });
  if (s < 86400) return t("sub.hour", { n: Math.floor(s / 3600) });
  return t("sub.day", { n: Math.floor(s / 86400) });
}

function maskURL(u: string) {
  try {
    const x = new URL(u);
    return `${x.protocol}//${x.host}/…`;
  } catch {
    return "…";
  }
}

// DeleteSubscription asks first and says how many lines go with it.
function DeleteSubscription({ sub, onClose, onDone }: { sub: Subscription; onClose: () => void; onDone: (ch: Change) => void }) {
  const { t } = useT();
  const toast = useToast();
  const [busy, setBusy] = useState(false);
  const remove = async () => {
    setBusy(true);
    try {
      onDone(await api.removeSubscription(sub.name));
    } catch (e) {
      toast.fail(e);
      setBusy(false);
    }
  };
  return (
    <Modal
      title={t("subdel.title", { name: sub.name })}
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
      <p className="text-[13px]">{sub.nodes > 0 ? t("subdel.lines", { n: sub.nodes }) : t("subdel.none")}</p>
    </Modal>
  );
}

export default function Subscriptions() {
  const { refresh } = useApp();
  const toast = useToast();
  const { t } = useT();
  const { data, error, reload } = usePoll(api.subscriptions, 10000);
  const [adding, setAdding] = useState(false);
  const [updating, setUpdating] = useState<string>();
  const [editing, setEditing] = useState<Subscription>();
  const [qr, setQR] = useState<string>();
  const [deleting, setDeleting] = useState<Subscription>();
  // Something changed: this page, the app's status and the sidebar's dot.
  const changed = () => {
    reload();
    refresh();
    subsChanged();
  };
  const undoToast = useUndoToast(changed, { hint: t("subdel.undoHint"), failed: t("subdel.undoFailed") });
  const ovr = usePoll(api.overrides, 10000);
  const [scope, setScope] = useState<string>();
  const overrides = ovr.data?.overrides ?? [];
  const inScope = (s: string) => overrides.filter((o) => o.scope === s);
  // Overrides whose subscription is gone wait for it; list them so they can be removed.
  const orphans = [...new Set(overrides.map((o) => o.scope))].filter((s) => s !== SCOPE_ALL && !data?.some((x) => subScope(x.name) === s));
  const scopeTitle = (s: string) => (s === SCOPE_ALL ? t("ovr.allTitle") : t("ovr.subTitle", { name: s.replace(/^subscription:/, "") }));

  // The real address is read only now, straight onto the clipboard.
  // The address is fetched on click; copyText takes the request itself, so
  // the clipboard write starts within the click (WebKit refuses it after
  // an await). A failed request shows its own error.
  const copyLink = async (name: string) => {
    try {
      if (!(await copyText(api.subscriptionURL(name)))) throw new Error(t("sub.copyFailed"));
      toast.ok(t("sub.linkCopied"));
    } catch (e) {
      toast.fail(e);
    }
  };

  const update = async (name?: string) => {
    setUpdating(name ?? "*");
    try {
      const res = await api.updateSubscriptions(name ? [name] : undefined);
      for (const r of res) r.error ? toast.fail(`${r.name}: ${(reasonText(r.error_code, r.error_args, r.error, t)?.text ?? r.error)}`) : toast.ok(t("sub.nodesResult", { name: r.name, n: r.nodes }));
    } catch (e) {
      toast.fail(e);
    } finally {
      setUpdating(undefined);
      changed();
    }
  };

  return (
    <>
      <PageHeader title={t("sub.title")} subtitle={t("sub.subtitle")}>
        {data && data.length > 0 && (
          <button className="btn-ghost" onClick={() => update()} disabled={!!updating}>
            <RefreshCw size={13} className={updating === "*" ? "animate-spin" : ""} /> {t("sub.updateAll")}
          </button>
        )}
        <button className="btn-primary" onClick={() => setAdding(true)}>
          <Plus size={14} /> {t("sub.add")}
        </button>
      </PageHeader>
      <div className="flex-1 space-y-3 overflow-y-auto px-10 pb-10">
        {!data && <PageLoad error={error} onRetry={reload} />}
        {data?.length === 0 && (
          <Empty icon={<Rss size={28} />} title={t("sub.empty")}>
            {t("sub.emptyBody")}
          </Empty>
        )}
        {data && ovr.data && (data.length > 0 || overrides.length > 0) &&
          (inScope(SCOPE_ALL).length ? (
            <div className="card flex items-center gap-4 p-4" data-overrides-scope={SCOPE_ALL}>
              <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg bg-fg/[0.05] text-muted">
                <Layers size={18} />
              </div>
              <div className="min-w-0 flex-1">
                <div className="font-medium">{t("ovr.allTitle")}</div>
                <OverridesLink items={inScope(SCOPE_ALL)} label={t("ovr.link")} onOpen={() => setScope(SCOPE_ALL)} />
              </div>
            </div>
          ) : (
            <div className="px-1" data-overrides-scope={SCOPE_ALL}>
              <OverridesLink items={[]} label={t("ovr.allTitle")} onOpen={() => setScope(SCOPE_ALL)} />
            </div>
          ))}
        {orphans.map((s) => (
          <div key={s} className="card flex items-center gap-4 p-4" data-overrides-scope={s}>
            <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg bg-fg/[0.05] text-muted">
              <Layers size={18} />
            </div>
            <div className="min-w-0 flex-1">
              <div dir="auto" className="truncate font-medium">{scopeTitle(s)}</div>
              <div className="text-[12px] text-warn">{t("ovr.orphan")}</div>
              <OverridesLink items={inScope(s)} label={t("ovr.link")} onOpen={() => setScope(s)} />
            </div>
          </div>
        ))}
        {data?.map((s) => (
          <div key={s.name} className="card flex items-center gap-4 p-4">
            <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg bg-accent/10 text-accent-ink">
              <Rss size={18} />
            </div>
            <div className="min-w-0 flex-1">
              <div className="font-medium">{s.name}</div>
              <div className="truncate text-[12px] text-muted">
                {maskURL(s.url)} · {t("sub.line", { nodes: s.nodes, ago: ago(t, s.updated_at) })}
                {" · "}
                {s.interval ? t("sub.every", { interval: s.interval.replace(/0m0s$/, "").replace(/0s$/, "") }) : t("subEdit.manual")}
                {s.filter || s.exclude || s.rename?.length || s.flag ? ` · ${t("sub.customized")}` : ""}
              </div>
              {ovr.data && <OverridesLink items={inScope(subScope(s.name))} label={t("ovr.link")} onOpen={() => setScope(subScope(s.name))} />}
              {s.usage && (s.usage.total > 0 || s.usage.expire) && <PlanBar usage={s.usage} />}
              {s.last_error && (
                <div className="mt-1 text-[12px] text-bad">
                  <div className="truncate">{t("sub.failing", { n: s.failures ?? 1, error: reasonText(s.last_error_code, s.last_error_args, s.last_error, t)?.text ?? s.last_error })}</div>
                  <div className="truncate text-muted">{s.updated_at ? t("sub.usingCache", { n: s.nodes, ago: ago(t, s.updated_at) }) : t("sub.neverOk")}</div>
                </div>
              )}
            </div>
            <button className="btn-icon" aria-label={t("sub.updateOne", { name: s.name })} title={t("sub.updateOne", { name: s.name })} onClick={() => update(s.name)} disabled={!!updating}>
              {updating === s.name ? <Loader2 size={14} className="animate-spin" /> : <RefreshCw size={14} />}
            </button>
            <button className="btn-icon" aria-label={t("sub.copyLink", { name: s.name })} title={t("sub.copyLink", { name: s.name })} onClick={() => copyLink(s.name)}>
              <Link size={14} />
            </button>
            <button className="btn-icon" aria-label={t("sub.qr", { name: s.name })} title={t("sub.qr", { name: s.name })} onClick={() => setQR(s.name)}>
              <QrCode size={14} />
            </button>
            <button className="btn-icon" aria-label={t("sub.edit", { name: s.name })} title={t("sub.edit", { name: s.name })} onClick={() => setEditing(s)}>
              <SlidersHorizontal size={14} />
            </button>
            <button
              className="btn-icon"
              aria-label={t("sub.delete", { name: s.name })}
              title={t("sub.delete", { name: s.name })}
              onClick={() => setDeleting(s)}
            >
              <Trash2 size={14} />
            </button>
          </div>
        ))}
      </div>
      {qr && <SubscriptionQR name={qr} onClose={() => setQR(undefined)} />}
      {deleting && (
        <DeleteSubscription
          sub={deleting}
          onClose={() => setDeleting(undefined)}
          onDone={(ch) => {
            setDeleting(undefined);
            changed();
            undoToast(ch);
          }}
        />
      )}
      {editing && (
        <SubscriptionEditor
          sub={editing}
          onClose={() => setEditing(undefined)}
          onDone={(refetch) => {
            setEditing(undefined);
            changed();
            // A new User-Agent: download it with that one now.
            if (refetch) void update(refetch);
          }}
        />
      )}
      {scope && ovr.data && (
        <OverridesDialog
          scope={scope}
          title={scopeTitle(scope)}
          all={overrides}
          patchFields={ovr.data.patch_fields}
          subs={data?.map((s) => s.name) ?? []}
          onClose={() => setScope(undefined)}
          onChanged={() => {
            ovr.reload();
            reload();
          }}
        />
      )}
      {adding && (
        <AddSubscriptionDialog
          onClose={() => setAdding(false)}
          onDone={() => {
            setAdding(false);
            changed();
          }}
        />
      )}
    </>
  );
}
