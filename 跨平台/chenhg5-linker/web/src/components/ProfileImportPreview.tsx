import { AlertTriangle } from "lucide-react";
import type { ImportSetting, ProfileImportResult } from "../api";
import { Checkbox } from "./ui";
import { useT } from "../i18n";
import { skipText } from "../skip";

const names = (xs: string[]) => xs.slice(0, 8).join(", ") + (xs.length > 8 ? ` +${xs.length - 8}` : "");

// Shared result contract with the existing Surge/Clash dry-run endpoints.
// Configuration content is never needed to render a preview. Fields past
// the counts are optional: what comes in by name, what it replaces, and
// subscriptions whose lines join the new main group.
// override and onOverride, when given, let the person take some of the
// config's settings of this computer; they are kept by default.
// takenByDefault: settings to tick before the person chooses. A config's
// DNS for line servers replaces nothing when this computer has none.
export const takenByDefault = (settings?: ImportSetting[]) =>
  (settings ?? []).filter((s) => s.key === "dns.proxy_server" && !s.current).map((s) => s.key);

// OwnRules lists the rules the person added, with the choice to keep them.
function OwnRules({ result, keep, onKeep }: { result: ProfileImportResult; keep?: boolean; onKeep?: (keep: boolean) => void }) {
  const { t } = useT();
  const all = result.own_rules ?? [];
  const n = all.filter((r) => !r.problem).length;
  const on = n > 0 && (keep ?? !!result.own_rules_kept);
  const list = (
    <span className="mt-1 block max-h-36 space-y-0.5 overflow-y-auto">
      {all.map((r) => (
        <span key={r.rule} className="block" data-own-rule>
          <span dir="ltr" className={`block break-all text-start font-mono text-[11px] ${r.problem ? "text-muted line-through" : on ? "" : "text-muted"}`}>{r.becomes ?? r.rule}</span>
          {r.problem && <span className="block break-words text-warn">{t("imp.ownRuleNot", { name: r.missing ?? "" })}</span>}
        </span>
      ))}
    </span>
  );
  if (!n) return <div className="mt-2 border-t border-line/60 pt-2" data-own-rules><div className="font-medium">{t("imp.ownRulesNone")}</div>{list}</div>;
  return (
    <label className="mt-2 flex items-start gap-2 border-t border-line/60 pt-2" data-own-rules>
      <Checkbox className="mt-0.5" checked={on} disabled={!onKeep} onChange={(e) => onKeep?.(e.target.checked)} />
      <span className="min-w-0 flex-1">
        <span className="block font-medium">{t(result.own_rules_known ? "imp.ownRules" : "imp.ownRulesOld", { n })}</span>
        <span className="block text-muted">{t(result.own_rules_known ? "imp.ownRulesHint" : "imp.ownRulesOldHint")}</span>
        {list}
      </span>
    </label>
  );
}

// keep and onKeep, when given, let the person choose whether the rules
// they added stay; undefined is what the daemon does by itself.
export function ProfileImportPreview({ result, override, onOverride, keep, onKeep }: { result: ProfileImportResult; override?: string[]; onOverride?: (keys: string[]) => void; keep?: boolean; onKeep?: (keep: boolean) => void }) {
  const { t } = useT();
  const shown = (s: ImportSetting, v: string) =>
    s.key === "mode" ? t(v === "global" ? "home.mode.all" : v === "direct" ? "home.mode.pause" : "home.mode.smart")
      : s.key === "dns.hosts" || s.key === "dns.policy" || s.key === "fake_ip_filter" ? t("imp.entries", { n: Number(v) })
      : v || "—";
  return <div className="mt-3 rounded-lg bg-fg/[0.03] p-3 text-[12px]" role="status">
    <div className="font-medium">{t("imp.configCounts", { nodes: result.proxies, groups: result.groups, rules: result.rules })}</div>
    {!!result.proxy_names?.length && <div className="mt-1 truncate text-muted">{t("clash.nodes")}: {names(result.proxy_names)}</div>}
    {!!result.group_names?.length && <div className="truncate text-muted">{t("clash.groups")}: {names(result.group_names)}</div>}
    {result.replaces && (
      <div className="mt-2 space-y-0.5 text-muted">
        <div className="font-medium text-fg">{t("clash.replaces", { p: result.replaces.proxies, g: result.replaces.groups, r: result.replaces.rules })}</div>
        <div>{t("clash.keeps")}</div>
        {!!result.in_subscription?.length && <div data-in-subscription>{t("imp.inSub", { n: result.in_subscription.length })}</div>}
        {!!result.subscriptions_added?.length && <div>{t("clash.subsAdded", { subs: result.subscriptions_added.join(", ") })}</div>}
        {!!result.subscriptions_join?.length && <div>{t("clash.subsJoin", { subs: result.subscriptions_join.join(", "), group: result.main_group ?? "" })}</div>}
        <div>{t("clash.restorePoint")}</div>
      </div>
    )}
    {!!result.own_rules?.length && <OwnRules result={result} keep={keep} onKeep={onKeep} />}
    {!!result.settings?.length && (
      <div className="mt-2 border-t border-line/60 pt-2">
        <div className="font-medium">{t("imp.localTitle")}</div>
        <div className="text-muted">{t("imp.localBody")}</div>
        <ul className="mt-1.5 space-y-1.5">
          {result.settings.map((s) => {
            const on = override ? override.includes(s.key) : s.overridden;
            return (
              <li key={s.key} className="flex items-start gap-2">
                <Checkbox
                  className="mt-0.5"
                  aria-label={t("imp.localTake", { setting: t(`imp.local.${s.key}` as "imp.local.mode") })}
                  checked={on}
                  disabled={!onOverride}
                  onChange={(e) => onOverride?.(e.target.checked ? [...(override ?? []), s.key] : (override ?? []).filter((k) => k !== s.key))}
                />
                <div className="min-w-0 flex-1">
                  <div className="font-medium">{t(`imp.local.${s.key}` as "imp.local.mode")}</div>
                  <div className="break-all text-muted">
                    {t(on ? "imp.localTaking" : "imp.localKeeping", { current: shown(s, s.current), imported: shown(s, s.imported) })}
                  </div>
                  {s.notes?.map((n) => <div key={n} className="break-all text-muted">{n}</div>)}
                </div>
              </li>
            );
          })}
        </ul>
      </div>
    )}
    {!!result.overrides?.length && (
      <div className="mt-2 border-t border-line/60 pt-2" data-kept-overrides>
        <div className="font-medium">{t("ovr.kept", { n: result.overrides.length })}</div>
        <ul className="mt-1 space-y-1">
          {result.overrides.map((o) => (
            <li key={o.name} className="min-w-0">
              <div className="flex min-w-0 items-center gap-1.5">
                <span dir="auto" className="truncate">{o.name}</span>
                <span className="shrink-0 text-muted">· {o.scope === "all" ? t("ovr.scopeAll") : o.scope.replace(/^subscription:/, "")}</span>
                {!o.enabled && !o.switched_off && <span className="shrink-0 text-muted">· {t("ovr.off")}</span>}
              </div>
              {o.switched_off && (
                <div className="flex items-start gap-1 text-warn">
                  <AlertTriangle size={12} className="mt-0.5 shrink-0" />
                  <span className="min-w-0 break-words">{t("ovr.switchedOff")}{o.warnings?.length ? ` ${o.warnings.join("; ")}` : ""}</span>
                </div>
              )}
            </li>
          ))}
        </ul>
      </div>
    )}
    {result.dropped?.map((item, index) => <div key={index} className="mt-1 text-bad">{skipText(t, item)}</div>)}
    {result.warnings?.map((warning, index) => <div key={index} className="mt-1 text-warn">{warning}</div>)}
  </div>;
}
