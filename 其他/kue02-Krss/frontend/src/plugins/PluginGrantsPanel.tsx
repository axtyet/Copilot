import { useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { Disclosure } from "@heroui/react";
import { ShieldCheck } from "lucide-react";
import { showToast } from "@/stores/toast-store";
import { HeroSwitch } from "@/components/ui/hero-switch";
import {
  Tooltip,
  TooltipContent,
  TooltipProvider,
  TooltipTrigger,
} from "@/components/ui/tooltip";
import { cn } from "@/lib/utils";
import { fetchPluginGrants, savePluginGrants } from "./api";
import { PluginNetHostsPanel } from "./PluginNetHostsPanel";
import { refreshPluginAreas } from "./useAreas";
import {
  describePluginPermission,
  emptyGrants,
  toGrantsInput,
  type GrantEntry,
  type PluginGrants,
} from "./grants";

/**
 * 插件授权面板（已安装卡片内）。
 *
 * 默认折起：标题行带「已授权 n / 共 m」摘要，展开后每条单行（说明 + 原始词 + 开关），
 * 收进 tooltip 的只有授权来源。读不到授权时整块不渲染（不给用户一组点不动的开关）。
 */
export function PluginGrantsPanel({ pluginId }: { pluginId: string }) {
  const { t, i18n } = useTranslation();
  const [grants, setGrants] = useState<PluginGrants>(() => emptyGrants(pluginId));
  const [loaded, setLoaded] = useState(false);
  const [failed, setFailed] = useState(false);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    let cancelled = false;
    fetchPluginGrants(pluginId)
      .then((result) => {
        if (cancelled) return;
        setGrants(result);
        setLoaded(true);
      })
      .catch(() => {
        if (cancelled) return;
        setFailed(true);
      });
    return () => {
      cancelled = true;
    };
  }, [pluginId]);

  if (failed) return null;
  if (!loaded) return null;

  const capabilityEntries = grants.capabilityEntries ?? [];
  const hostEntries = grants.hostEntries ?? [];
  const replaceEntries = grants.replaceEntries ?? [];
  const allEntries = [...capabilityEntries, ...hostEntries, ...replaceEntries];
  const total = allEntries.length;
  // 内置插件不逐条授权，声明即视为已授予（与开关禁用态一致）。
  const grantedCount = grants.builtin
    ? total
    : allEntries.filter((row) => row.granted).length;
  const allGranted = total > 0 && grantedCount === total;
  const summaryClass =
    grants.builtin || allGranted
      ? "bg-success/10 text-success"
      : grantedCount === 0
        ? "bg-secondary text-muted-foreground"
        : "bg-secondary text-foreground";
  const summaryDotClass =
    grants.builtin || allGranted
      ? "bg-success"
      : grantedCount === 0
        ? "bg-muted-foreground/45"
        : "bg-warning";

  const persist = async (old: PluginGrants, next: PluginGrants) => {
    setSaving(true);
    try {
      const saved = await savePluginGrants(pluginId, toGrantsInput(next));
      setGrants(saved);
      // 授权变了 ⇒ 贡献级 requirePermissions 的下发结果也变了：重新拉一次 areas 贡献表
      // （必须走 useAreas 的 refreshPluginAreas，才会更新模块级缓存并通知各挂点）。
      await refreshPluginAreas();
    } catch (error) {
      showToast(
        `${t("plugin_grants.save_failed")}：${error instanceof Error ? error.message : ""}`,
      );
      // 失败回滚到保存前的状态，不保留乐观翻转。
      setGrants(old);
    } finally {
      setSaving(false);
    }
  };

  const toggleEntry = (kind: "capability" | "host" | "replace", value: string) => {
    if (grants.builtin || saving) return;
    const patch = (rows: GrantEntry[]): GrantEntry[] =>
      rows.map((row) =>
        row.value === value ? { ...row, granted: !row.granted } : row,
      );
    const old = grants;
    const next: PluginGrants = {
      ...grants,
      capabilityEntries:
        kind === "capability" ? patch(capabilityEntries) : capabilityEntries,
      hostEntries: kind === "host" ? patch(hostEntries) : hostEntries,
      replaceEntries:
        kind === "replace" ? patch(replaceEntries) : replaceEntries,
    };
    void persist(old, next);
  };

  const describe = (entry: GrantEntry): string => {
    const lang = i18n.language?.startsWith("en") ? "en" : "zh";
    return describePluginPermission(entry.value, entry.description, lang, t);
  };

  const renderRow = (kind: "capability" | "host" | "replace", entry: GrantEntry) => {
    const disabled = grants.builtin || entry.unknown;
    const sourceLabel = entry.source ? t(`plugin_grants.source.${entry.source}`) : t("plugin_grants.ungranted");
    const isHost = kind === "host";
    const isReplace = kind === "replace";
    const isWildcard = isHost && entry.value === "*";
    // 能力词：人话说明为主、原始词为次级小字；域名：直接显示域名（通配 * 换成说明 + 星号），不重复渲染两遍。
    // 替换设施：人话说明 + 设施词次级小字；同一目标被多个插件声明时附一句冲突提示。
    const label = entry.unknown
      ? t("plugin_grants.unknown")
      : isHost
        ? isWildcard
          ? t("plugin_grants.wildcard_host")
          : entry.value
        : isReplace
          ? t(`plugin_grants.replace_${entry.value}`)
          : describe(entry);
    const showCode = !isHost || isWildcard;
    const conflictOthers = (grants.replacesConflicts ?? {})[entry.value] ?? [];
    const conflictOthersFiltered = conflictOthers.filter(
      (id) => id !== grants.pluginId,
    );
    return (
      <div
        key={`${kind}:${entry.value}`}
        data-slot="plugin-grant-row"
        data-grant={entry.value}
        className={cn(
          "flex min-h-9 items-center gap-2.5 rounded-md px-2 py-1.5",
          !disabled && "transition-colors hover:bg-secondary/45",
        )}
      >
        <TooltipProvider delayDuration={200}>
          <Tooltip>
            <TooltipTrigger asChild>
              <span
                tabIndex={0}
                aria-label={sourceLabel}
                className="flex min-w-0 flex-1 flex-wrap items-center gap-x-1.5 gap-y-0.5 text-left"
              >
                <span
                  className={cn(
                    "min-w-0 text-xs leading-5 text-foreground",
                    isHost && !isWildcard && "truncate font-mono text-[11.5px]",
                    !entry.granted && "text-muted-foreground",
                  )}
                >
                  {label}
                </span>
                {showCode && (
                  <code className="shrink-0 rounded bg-secondary px-1.5 py-0.5 font-mono text-[10px] leading-none text-muted-foreground">
                    {entry.value}
                  </code>
                )}
              </span>
            </TooltipTrigger>
            <TooltipContent>{sourceLabel}</TooltipContent>
          </Tooltip>
        </TooltipProvider>
        {isReplace && conflictOthersFiltered.length > 0 && (
          <span
            data-slot="plugin-replace-conflict"
            className="shrink-0 rounded-full bg-warning/15 px-1.5 py-0.5 text-[10px] font-medium leading-4 text-foreground"
            title={conflictOthersFiltered.join(", ")}
          >
            {t("plugin_grants.replace_conflict", { count: conflictOthersFiltered.length + 1 })}
          </span>
        )}
        <HeroSwitch
          isSelected={entry.granted}
          isDisabled={disabled || saving}
          onChange={() => toggleEntry(kind, entry.value)}
          aria-label={label}
        />
      </div>
    );
  };

  const renderSection = (
    titleKey: string,
    kind: "capability" | "host" | "replace",
    entries: GrantEntry[],
  ) => {
    if (entries.length === 0) return null;
    return (
      <section key={kind} data-slot="plugin-grant-section" data-grant-section={kind}>
        <div className="border-b border-border/45 bg-secondary/35 px-3 py-1.5">
          <h4 className="text-[11px] font-medium text-muted-foreground">
            {t(titleKey)}
          </h4>
        </div>
        <div
          className={cn(
            "px-1.5 py-1",
            kind === "host" && "max-h-56 overflow-y-auto",
          )}
        >
          <div className="space-y-0.5">
            {entries.map((entry) => renderRow(kind, entry))}
          </div>
        </div>
      </section>
    );
  };

  return (
    <div data-slot="plugin-grants" className="border-t border-border/50">
      <Disclosure>
        <Disclosure.Heading>
          <Disclosure.Trigger
            className="flex w-full items-center gap-2 px-3.5 py-2.5 text-left"
            aria-label={t("plugin_grants.title")}
          >
            <ShieldCheck
              className="size-3.5 shrink-0 text-muted-foreground"
              aria-hidden
            />
            <span className="text-xs font-medium text-foreground">
              {t("plugin_grants.title")}
            </span>
            <span
              data-slot="plugin-grants-summary"
              className={cn(
                "inline-flex items-center gap-1.5 rounded-full px-2 py-0.5 text-[10.5px] font-medium tabular-nums",
                summaryClass,
              )}
            >
              <span
                className={cn("size-1.5 shrink-0 rounded-full", summaryDotClass)}
                aria-hidden
              />
              {t("plugin_grants.summary", { granted: grantedCount, total })}
            </span>
            <Disclosure.Indicator className="ml-auto size-4 text-muted-foreground" />
          </Disclosure.Trigger>
        </Disclosure.Heading>
        <Disclosure.Content>
          <Disclosure.Body className="px-3.5 pb-3.5">
            <p className="mb-2.5 text-[11px] leading-relaxed text-muted-foreground">
              {t("plugin_grants.hint")}
            </p>
            {grants.builtin && (
              <p className="mb-2.5 rounded-md bg-secondary/50 px-2.5 py-2 text-[11px] leading-relaxed text-muted-foreground">
                {t("plugin_grants.builtin")}
              </p>
            )}
            {total === 0 ? (
              <div className="rounded-lg border border-dashed border-border/70 px-3 py-3 text-center text-[11px] text-muted-foreground">
                {t("plugin_grants.empty")}
              </div>
            ) : (
              <div className="divide-y divide-border/50 overflow-hidden rounded-lg border border-border/60 bg-card">
                {renderSection("plugin_grants.capabilities", "capability", capabilityEntries)}
                {renderSection("plugin_grants.hosts", "host", hostEntries)}
                {renderSection("plugin_grants.replaces", "replace", replaceEntries)}
              </div>
            )}
            <div className="mt-3">
              <PluginNetHostsPanel pluginId={pluginId} />
            </div>
          </Disclosure.Body>
        </Disclosure.Content>
      </Disclosure>
    </div>
  );
}
