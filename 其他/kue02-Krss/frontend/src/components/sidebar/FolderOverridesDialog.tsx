import { useCallback, useEffect, useMemo, useState, type ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { FeedAvatar } from "@/components/ui/feed-avatar";
import { FeedBadgeCatalogIcon } from "@/components/feed/FeedBadgeCatalogIcon";
import { buildFeedBadgeCatalog } from "@/lib/feed-badges";
import { Dialog, DialogContent, DialogTitle } from "@/components/ui/dialog";
import { PillChoiceGroup } from "@/components/ui/pill-choice-group";
import { useIsMobile } from "@/hooks/useIsMobile";
import { useUpdateFeedsOverrides } from "@/hooks/useFeeds";
import { SyncFeedFieldControl } from "@/components/settings/SyncFeedFieldControl";
import { fieldShowsInEdit } from "@/plugins/syncFields";
import { findPluginById, usePluginCatalog } from "@/plugins/usePluginCatalog";
import { PluginIcon } from "@/plugins/icons";
import { resolvePluginIcon } from "@/plugins/plugin-icon-resolve";
import { PluginDeclarativePanel } from "@/plugins/DeclarativePanel";
import { useContributions } from "@/plugins/useContributions";
import type {
  PluginContribution,
  PluginMeta,
  PluginSelection,
  SyncFeedField,
} from "@/plugins/types";
import { cn } from "@/lib/utils";
import type { Feed, FeedArticleMode } from "@/types/api";
import {
  AlertCircle,
  ArrowRight,
  BookOpen,
  Folder,
  FolderCog,
  Puzzle,
  Sparkles,
  X,
} from "lucide-react";
import {
  computeFolderOverridesDiff,
  hasOverrideSelection,
  isPluginFieldDiff,
  type AiChoice,
  type ArticleModeChoice,
  type FolderOverrideSelection,
  type PluginFieldTarget,
  type ProxyChoice,
  type BadgeScopeChoice,
  type BadgeVisibilityChoice,
} from "./folder-overrides-diff";

interface FolderOverridesDialogProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  folderId?: string | null;
  folderName?: string;
  /** 这个分类下的订阅完整对象（确认弹窗要按当前值算变化明细） */
  feeds: Feed[];
}

/** 卡片容器与设置行：与编辑订阅弹窗（docs/design/edit-feed）同一套语言。 */
const cardClass =
  "rounded-[14px] border border-border/60 bg-card shadow-nf-sm max-md:rounded-[13px]";
const rowClass =
  "flex min-h-[52px] items-center justify-between gap-4 py-2.5 max-md:min-h-[50px] max-md:gap-3";
const overrideRowClass = cn(rowClass, "max-md:flex-wrap max-md:gap-y-2");
const rowLabelClass = "text-[13.5px] font-medium text-foreground";

type Section = "ai" | "reading" | "plugins";
const SECTION_ORDER: Section[] = ["ai", "reading", "plugins"];
const SECTION_LABEL_KEYS: Record<Section, string> = {
  ai: "feeds.edit_section_ai",
  reading: "feeds.folder_overrides_section_reading_network",
  plugins: "feeds.edit_section_plugins",
};
const SECTION_ICONS: Record<Section, typeof Sparkles> = {
  ai: Sparkles,
  reading: BookOpen,
  plugins: Puzzle,
};

type PluginFieldMode = "keep" | "set";
interface PluginFieldDraft {
  mode: PluginFieldMode;
  value: string;
}

interface FolderPluginGroup {
  pluginId: string;
  feeds: Feed[];
  meta?: PluginMeta;
  name: string;
  fields: SyncFeedField[];
  status: "loading" | "unavailable" | "no-fields" | "ready";
}

interface FolderEditPanelGroup {
  pluginId: string;
  meta?: PluginMeta;
  name: string;
  panels: PluginContribution[];
}

interface FolderPluginCard {
  pluginId: string;
  sync?: FolderPluginGroup;
  panels?: FolderEditPanelGroup;
}

/** AiChoice → 提交给接口的值：keep=undefined（省略字段），global=null（跟随全局），其余 true/false */
function aiChoiceToValue(choice: AiChoice): boolean | null | undefined {
  if (choice === "keep") return undefined;
  if (choice === "global") return null;
  return choice === "on";
}

/** ArticleModeChoice → 提交给接口的值：keep=undefined，global=null，其余枚举值 */
function articleModeChoiceToValue(
  choice: ArticleModeChoice,
): FeedArticleMode | null | undefined {
  if (choice === "keep") return undefined;
  if (choice === "global") return null;
  return choice;
}

function OverrideRow({
  label,
  description,
  descriptionClassName,
  children,
}: {
  label: string;
  description?: string;
  descriptionClassName?: string;
  children: ReactNode;
}) {
  return (
    <div data-override-row={label} className={overrideRowClass}>
      <div className="min-w-0">
        <div className={rowLabelClass}>{label}</div>
        {description && (
          <div
            className={cn(
              "mt-0.5 max-w-[360px] text-xs leading-relaxed text-muted-foreground max-md:max-w-none",
              descriptionClassName,
            )}
          >
            {description}
          </div>
        )}
      </div>
      {children}
    </div>
  );
}

function AiOverrideRow({
  label,
  value,
  onChange,
  onLabel,
  offLabel,
}: {
  label: string;
  value: AiChoice;
  onChange: (value: AiChoice) => void;
  onLabel: string;
  offLabel: string;
}) {
  const { t } = useTranslation();
  return (
    <OverrideRow label={label}>
      <PillChoiceGroup<AiChoice>
        ariaLabel={label}
        value={value}
        onChange={onChange}
        options={[
          { value: "keep", label: t("feeds.bulk_keep_unchanged") },
          { value: "global", label: t("feeds.follow_global") },
          { value: "on", label: onLabel },
          { value: "off", label: offLabel },
        ]}
      />
    </OverrideRow>
  );
}

/**
 * 分类批量设置：把这一分类下所有订阅的「自动翻译 / 自动摘要 / 自动质量打分 / 正文打开方式 /
 * 代理」一次设好。点保存先弹确认层，按当前真实值列出会变化的订阅与字段，确认后才提交。
 */
export function FolderOverridesDialog({
  open,
  onOpenChange,
  folderId,
  folderName,
  feeds,
}: FolderOverridesDialogProps) {
  const { t } = useTranslation();
  const isMobile = useIsMobile();
  const folderEditContributions = useContributions("folder.edit");
  const [section, setSection] = useState<Section>("ai");
  const [autoTranslate, setAutoTranslate] = useState<AiChoice>("keep");
  const [autoSummary, setAutoSummary] = useState<AiChoice>("keep");
  const [qualityAutoScore, setQualityAutoScore] = useState<AiChoice>("keep");
  const [articleMode, setArticleMode] = useState<ArticleModeChoice>("keep");
  const [proxyMode, setProxyMode] = useState<
    "inherit" | "proxy" | "direct" | undefined
  >(undefined);
  const [badgeEnabled, setBadgeEnabled] = useState<AiChoice>("keep");
  const [badgeScope, setBadgeScope] = useState<BadgeScopeChoice>("keep");
  const [badgeVisibility, setBadgeVisibility] = useState<
    Record<string, BadgeVisibilityChoice>
  >({});
  const [error, setError] = useState<string | null>(null);
  const [confirmOpen, setConfirmOpen] = useState(false);
  const [pluginFieldDrafts, setPluginFieldDrafts] = useState<
    Record<string, Record<string, PluginFieldDraft>>
  >({});
  const pluginCatalog = usePluginCatalog();
  const plugins = pluginCatalog.data;
  const pluginsLoading = pluginCatalog.isLoading;
  const updateOverrides = useUpdateFeedsOverrides();
  const pending = updateOverrides.isPending;
  const badgeCatalog = useMemo(
    () => buildFeedBadgeCatalog(plugins, t),
    [plugins, t],
  );
  const folderPluginSelection = useMemo<PluginSelection>(
    () => (folderId == null ? {} : { folderId: String(folderId) }),
    [folderId],
  );

  useEffect(() => {
    if (!open) return;
    /* eslint-disable react-hooks/set-state-in-effect */
    setSection("ai");
    setAutoTranslate("keep");
    setAutoSummary("keep");
    setQualityAutoScore("keep");
    setArticleMode("keep");
    setProxyMode(undefined);
    setBadgeEnabled("keep");
    setBadgeScope("keep");
    setBadgeVisibility({});
    setPluginFieldDrafts({});
    setError(null);
    setConfirmOpen(false);
    /* eslint-enable react-hooks/set-state-in-effect */
  }, [open]);

  // 当前文件夹整棵子树里由同步源插件托管的订阅：按 pluginId 分组（宿主不写死任何插件）
  const pluginGroups = useMemo<FolderPluginGroup[]>(() => {
    const byPlugin = new Map<string, Feed[]>();
    for (const feed of feeds) {
      if (feed.sourceType !== "plugin") continue;
      const pluginId = feed.syncSource?.pluginId;
      if (!pluginId) continue;
      const list = byPlugin.get(pluginId);
      if (list) list.push(feed);
      else byPlugin.set(pluginId, [feed]);
    }
    return [...byPlugin.entries()]
      .sort(([a], [b]) => a.localeCompare(b))
      .map(([pluginId, pluginFeeds]) => {
        const meta = findPluginById(plugins, pluginId);
        const name =
          meta?.name || pluginFeeds[0]?.syncSource?.label || pluginId;
        const fields = (meta?.sync?.feedFields ?? []).filter(fieldShowsInEdit);
        let status: FolderPluginGroup["status"];
        if (!meta) {
          status = pluginsLoading ? "loading" : "unavailable";
        } else if (!meta.enabled) {
          status = "unavailable";
        } else if (fields.length === 0) {
          status = "no-fields";
        } else {
          status = "ready";
        }
        return {
          pluginId,
          feeds: pluginFeeds,
          meta,
          name,
          fields,
          status,
        };
      });
  }, [feeds, plugins, pluginsLoading]);

  // 文件夹编辑弹窗「来自插件」的声明式面板贡献（如 r18guard 的文件夹 R18 开关）。
  // folder.edit 只接受 panel:true + action；没有 folderId 时不渲染，避免向插件传空选择。
  const folderPanelGroups = useMemo<FolderEditPanelGroup[]>(() => {
    if (folderId == null) return [];
    const byPlugin = new Map<string, PluginContribution[]>();
    for (const contribution of folderEditContributions) {
      if (!contribution.plugin || !contribution.panel || !contribution.action) continue;
      const list = byPlugin.get(contribution.plugin);
      if (list) list.push(contribution);
      else byPlugin.set(contribution.plugin, [contribution]);
    }
    return [...byPlugin.entries()]
      .sort(([a], [b]) => a.localeCompare(b))
      .map(([pluginId, panels]) => {
        const meta = findPluginById(plugins, pluginId);
        return {
          pluginId,
          meta,
          name: meta?.name || pluginId,
          panels: panels
            .slice()
            .sort((a, b) => (a.order ?? 0) - (b.order ?? 0) || a.id.localeCompare(b.id)),
        };
      });
  }, [folderEditContributions, folderId, plugins]);

  // 同步源字段分组与声明式面板分组按 pluginId 合并成同一张插件卡，避免同一插件出现两张卡。
  const folderPluginCards = useMemo<FolderPluginCard[]>(() => {
    const byPlugin = new Map<string, FolderPluginCard>();
    for (const group of pluginGroups) {
      byPlugin.set(group.pluginId, { pluginId: group.pluginId, sync: group });
    }
    for (const group of folderPanelGroups) {
      const existing = byPlugin.get(group.pluginId);
      if (existing) existing.panels = group;
      else byPlugin.set(group.pluginId, { pluginId: group.pluginId, panels: group });
    }
    return [...byPlugin.values()].sort((a, b) =>
      a.pluginId.localeCompare(b.pluginId),
    );
  }, [folderPanelGroups, pluginGroups]);

  /** 批量开启「设置」时的初值：同组所有订阅当前值一致就回显该值；不一致时用字段缺省/首个选项兜底 */
  const initialPluginFieldValue = (
    group: FolderPluginGroup,
    field: SyncFeedField,
  ): string => {
    const currentValues = group.feeds.map(
      (feed) => feed.syncFields?.[field.id] ?? field.default ?? "",
    );
    if (new Set(currentValues).size === 1) {
      return currentValues[0] ?? "";
    }
    if (field.default !== undefined) return field.default;
    if (field.type === "select") return field.options?.[0]?.value ?? "";
    return "";
  };

  const activePluginTargets = useMemo<PluginFieldTarget[]>(() => {
    const targets: PluginFieldTarget[] = [];
    for (const group of pluginGroups) {
      if (group.status !== "ready") continue;
      const drafts = pluginFieldDrafts[group.pluginId];
      if (!drafts) continue;
      for (const field of group.fields) {
        const draft = drafts[field.id];
        if (draft?.mode === "set") {
          targets.push({
            pluginId: group.pluginId,
            field,
            value: draft.value,
          });
        }
      }
    }
    return targets;
  }, [pluginGroups, pluginFieldDrafts]);

  const setPluginFieldMode = (
    group: FolderPluginGroup,
    field: SyncFeedField,
    mode: PluginFieldMode,
  ) => {
    setPluginFieldDrafts((prev) => {
      const pluginDrafts = prev[group.pluginId] ?? {};
      const current = pluginDrafts[field.id];
      const nextDraft: PluginFieldDraft =
        mode === "set"
          ? {
              mode: "set",
              value:
                current?.mode === "set"
                  ? current.value
                  : initialPluginFieldValue(group, field),
            }
          : { mode: "keep", value: current?.value ?? "" };
      return {
        ...prev,
        [group.pluginId]: { ...pluginDrafts, [field.id]: nextDraft },
      };
    });
  };

  const setPluginFieldValue = (
    pluginId: string,
    fieldId: string,
    value: string,
  ) => {
    setPluginFieldDrafts((prev) => ({
      ...prev,
      [pluginId]: {
        ...(prev[pluginId] ?? {}),
        [fieldId]: { mode: "set", value },
      },
    }));
  };

  const selection: FolderOverrideSelection = useMemo(
    () => ({
      autoTranslate,
      autoSummary,
      qualityAutoScore,
      articleMode,
      proxyMode,
      badgeEnabled,
      badgeScope,
      badgeVisibility,
    }),
    [
      autoTranslate,
      autoSummary,
      qualityAutoScore,
      articleMode,
      proxyMode,
      badgeEnabled,
      badgeScope,
      badgeVisibility,
    ],
  );
  const diff = useMemo(
    () => computeFolderOverridesDiff(feeds, selection, activePluginTargets),
    [feeds, selection, activePluginTargets],
  );
  const selectionActive =
    hasOverrideSelection(selection) || activePluginTargets.length > 0;

  const proxyValue: ProxyChoice = proxyMode ?? "keep";
  const displayName = folderName?.trim() || "—";
  const saveDisabled = feeds.length === 0 || pending || !selectionActive;

  const handleSubmit = (event: React.FormEvent) => {
    event.preventDefault();
    if (saveDisabled) return;
    setError(null);
    setConfirmOpen(true);
  };

  const handleConfirmSubmit = async () => {
    if (pending || diff.changedIds.length === 0) return;
    setError(null);
    try {
      const result = await updateOverrides.mutateAsync({
        feedIds: diff.standardChangedIds,
        autoTranslate: aiChoiceToValue(autoTranslate),
        autoSummary: aiChoiceToValue(autoSummary),
        qualityAutoScore: aiChoiceToValue(qualityAutoScore),
        articleMode: articleModeChoiceToValue(articleMode),
        proxyMode,
        ...(diff.pluginUpdates.length > 0
          ? { pluginUpdates: diff.pluginUpdates }
          : {}),
        ...(diff.badgeUpdates.length > 0
          ? { badgeUpdates: diff.badgeUpdates }
          : {}),
      });
      setConfirmOpen(false);
      if (result.failed > 0) {
        // 部分失败：关闭确认层，保留主弹窗与已选档位，用户可重试
        setError(
          t("feeds.bulk_update_partial", {
            failed: result.failed,
            total: result.total,
          }),
        );
        return;
      }
      onOpenChange(false);
    } catch {
      setConfirmOpen(false);
      setError(t("feeds.bulk_update_failed"));
    }
  };

  // 确认层打开时，主弹窗不能被 Esc / 遮罩顺带关掉；确认层自己关闭只收起确认层
  const handleMainOpenChange = (next: boolean) => {
    if (confirmOpen && !next) return;
    onOpenChange(next);
  };
  const guardMainOutside = useCallback(
    (event: { preventDefault: () => void }) => {
      if (confirmOpen) event.preventDefault();
    },
    [confirmOpen],
  );
  const guardMainEscape = useCallback(
    (event: KeyboardEvent) => {
      if (confirmOpen) event.preventDefault();
    },
    [confirmOpen],
  );
  const handleConfirmOpenChange = (next: boolean) => {
    if (!next && pending) return;
    setConfirmOpen(next);
  };

  const closeButton = (
    <button
      type="button"
      onClick={() => onOpenChange(false)}
      aria-label={t("entry.close")}
      title={t("entry.close")}
      className="flex size-8 shrink-0 items-center justify-center rounded-lg text-muted-foreground transition-colors hover:bg-item-hover hover:text-foreground"
    >
      <X className="size-[17px]" aria-hidden="true" />
    </button>
  );

  const statusText = pending ? t("settings.saving") : "";

  const railIdentityBlock = (
    <div className="flex flex-col gap-2.5 px-2 pb-4">
      <div className="flex size-[38px] items-center justify-center rounded-[11px] border border-border/60 bg-card text-muted-foreground shadow-nf-sm">
        <Folder className="size-[18px]" strokeWidth={1.7} aria-hidden="true" />
      </div>
      <div className="min-w-0">
        <div className="line-clamp-2 break-words text-[17px] font-semibold leading-[1.28] tracking-[-0.01em] text-foreground">
          {displayName}
        </div>
        <div className="mt-[3px] text-[11.5px] leading-[1.3] text-muted-foreground tabular-nums">
          {t("feeds.folder_overrides_feed_count", { count: feeds.length })}
        </div>
      </div>
    </div>
  );

  const mobileIdentityBlock = (
    <div className="flex min-w-0 items-center gap-2.5">
      <div className="flex size-[38px] shrink-0 items-center justify-center rounded-[11px] border border-border/60 bg-card text-muted-foreground shadow-nf-sm">
        <Folder className="size-[18px]" strokeWidth={1.7} aria-hidden="true" />
      </div>
      <div className="min-w-0 flex-1">
        <div className="truncate text-[17px] font-semibold leading-[1.28] tracking-[-0.01em] text-foreground">
          {displayName}
        </div>
        <div className="mt-0.5 text-[11.5px] leading-[1.3] text-muted-foreground tabular-nums">
          {t("feeds.folder_overrides_feed_count", { count: feeds.length })}
        </div>
      </div>
    </div>
  );

  const aiPane = (
    <section className={cn(cardClass, "px-3.5 pb-1.5 pt-2 md:px-4")}>
      <div className="pb-2 pt-0.5 text-xs font-semibold tracking-[0.03em] text-muted-foreground">
        {t("feeds.overrides_group")}
      </div>
      <div className="divide-y divide-border/50">
        <AiOverrideRow
          label={t("feeds.auto_translate")}
          value={autoTranslate}
          onChange={setAutoTranslate}
          onLabel={t("feeds.on")}
          offLabel={t("feeds.off")}
        />
        <AiOverrideRow
          label={t("feeds.auto_summary")}
          value={autoSummary}
          onChange={setAutoSummary}
          onLabel={t("feeds.on")}
          offLabel={t("feeds.off")}
        />
        <AiOverrideRow
          label={t("feeds.quality_auto_score")}
          value={qualityAutoScore}
          onChange={setQualityAutoScore}
          onLabel={t("feeds.on")}
          offLabel={t("feeds.off")}
        />
      </div>
    </section>
  );

  const readingNetworkPane = (
    <div className="flex flex-col gap-3 md:gap-3.5">
      <section
        className={cn(
          cardClass,
          "divide-y divide-border/50 px-3.5 py-1 md:px-4",
        )}
      >
        <OverrideRow label={t("feeds.reader_mode")}>
          <PillChoiceGroup<ArticleModeChoice>
            ariaLabel={t("feeds.reader_mode")}
            value={articleMode}
            onChange={setArticleMode}
            options={[
              { value: "keep", label: t("feeds.bulk_keep_unchanged") },
              { value: "global", label: t("feeds.follow_global") },
              { value: "reader", label: t("feeds.reader_mode_on") },
              { value: "rss", label: t("feeds.reader_mode_off") },
              { value: "site", label: t("feeds.reader_mode_site") },
            ]}
          />
        </OverrideRow>
      </section>
      <section
        className={cn(
          cardClass,
          "divide-y divide-border/50 px-3.5 py-1 md:px-4",
        )}
        data-testid="folder-overrides-badges"
      >
        <OverrideRow
          label={t("feeds.feed_badge_override_title")}
          description={t("feeds.feed_badge_override_hint")}
          descriptionClassName="max-w-[288px]"
        >
          <PillChoiceGroup<AiChoice>
            ariaLabel={t("feeds.feed_badge_override_title")}
            value={badgeEnabled}
            onChange={setBadgeEnabled}
            options={[
              { value: "keep", label: t("feeds.bulk_keep_unchanged") },
              { value: "global", label: t("feeds.follow_global") },
              { value: "on", label: t("feeds.on") },
              { value: "off", label: t("feeds.off") },
            ]}
          />
        </OverrideRow>
        <OverrideRow label={t("feeds.feed_badge_scope_label")}>
          <PillChoiceGroup<BadgeScopeChoice>
            ariaLabel={t("feeds.feed_badge_scope_label")}
            value={badgeScope}
            onChange={setBadgeScope}
            options={[
              { value: "keep", label: t("feeds.bulk_keep_unchanged") },
              { value: "global", label: t("feeds.follow_global") },
              { value: "sidebar", label: t("feeds.feed_badge_scope_sidebar") },
              { value: "entries", label: t("feeds.feed_badge_scope_entries") },
              { value: "both", label: t("feeds.feed_badge_scope_both") },
            ]}
          />
        </OverrideRow>
        <div className="py-2.5">
          <div className={rowLabelClass}>
            {t("feeds.feed_badge_visibility_label")}
          </div>
          <div className="mt-2 flex flex-col gap-1.5">
            {badgeCatalog.map((entry) => (
              <div
                key={entry.key}
                data-badge-key={entry.key}
                className="flex flex-wrap items-center justify-between gap-2"
              >
                <div className="flex min-w-0 items-center gap-2">
                  <span className="flex size-6 shrink-0 items-center justify-center overflow-hidden rounded-full bg-secondary/70 text-muted-foreground">
                    <FeedBadgeCatalogIcon entry={entry} />
                  </span>
                  <span className="truncate text-[12.5px] text-foreground">
                    {entry.label}
                  </span>
                </div>
                <PillChoiceGroup<BadgeVisibilityChoice>
                  ariaLabel={entry.label}
                  value={badgeVisibility[entry.key] ?? "keep"}
                  onChange={(choice) =>
                    setBadgeVisibility((prev) => ({
                      ...prev,
                      [entry.key]: choice,
                    }))
                  }
                  options={[
                    { value: "keep", label: t("feeds.bulk_keep_unchanged") },
                    { value: "global", label: t("feeds.follow_global") },
                    { value: "show", label: t("feeds.feed_badge_show") },
                    { value: "hide", label: t("feeds.feed_badge_hide") },
                  ]}
                />
              </div>
            ))}
          </div>
        </div>
      </section>
      <section className={cn(cardClass, "px-3.5 py-1 md:px-4")}>
        <OverrideRow label={t("proxy.override_label")}>
          <PillChoiceGroup<ProxyChoice>
            ariaLabel={t("proxy.override_label")}
            value={proxyValue}
            onChange={(choice) =>
              setProxyMode(choice === "keep" ? undefined : choice)
            }
            options={[
              { value: "keep", label: t("feeds.bulk_keep_unchanged") },
              { value: "inherit", label: t("proxy.follow_parent") },
              { value: "proxy", label: t("proxy.use_proxy") },
              { value: "direct", label: t("proxy.direct") },
            ]}
          />
        </OverrideRow>
      </section>
    </div>
  );

  const pluginsPane = (
    <div
      className="flex flex-col gap-3 md:gap-3.5"
      data-testid="folder-overrides-plugins-pane"
    >
      {folderPluginCards.length === 0 ? (
        <section
          className={cn(
            cardClass,
            "flex flex-col items-center gap-2 border-dashed bg-card/50 px-4 py-8 text-center",
          )}
          data-testid="folder-overrides-plugins-empty"
        >
          <div className="flex size-10 items-center justify-center rounded-[11px] border border-border/60 bg-secondary/40 text-muted-foreground">
            <Puzzle className="size-[18px]" aria-hidden="true" />
          </div>
          <div className="text-[13.5px] font-semibold text-foreground">
            {t("feeds.folder_overrides_plugins_empty_title")}
          </div>
          <p className="max-w-[320px] text-xs leading-relaxed text-muted-foreground">
            {t("feeds.folder_overrides_plugins_empty_desc")}
          </p>
        </section>
      ) : (
        folderPluginCards.map((card) => {
          const sync = card.sync;
          const panelGroup = card.panels;
          const meta = sync?.meta ?? panelGroup?.meta;
          const name = sync?.name ?? panelGroup?.name ?? card.pluginId;
          const iconName = meta?.icon;
          const hasIcon = Boolean(iconName && resolvePluginIcon(iconName, card.pluginId).kind !== "none");
          return (
            <section
              key={card.pluginId}
              className={cn(cardClass, "overflow-hidden")}
              data-plugin-id={card.pluginId}
              data-testid={`folder-override-plugin-group-${card.pluginId}`}
            >
              <div className="flex items-center gap-2 px-3.5 py-2.5 md:px-4">
                <span className="flex size-7 shrink-0 items-center justify-center rounded-[8px] border border-border/60 bg-secondary/50 text-muted-foreground">
                  {hasIcon ? (
                    <PluginIcon
                      name={iconName}
                      pluginId={card.pluginId}
                      className="size-4"
                      strokeWidth={1.75}
                    />
                  ) : (
                    <Puzzle className="size-4" aria-hidden="true" />
                  )}
                </span>
                <span className="min-w-0 flex-1 truncate text-[13px] font-semibold text-foreground">
                  {name}
                </span>
                {sync && (
                  <span className="shrink-0 rounded-full bg-secondary/70 px-1.5 py-0.5 text-[10.5px] font-medium text-muted-foreground tabular-nums">
                    {t("feeds.folder_overrides_plugin_feed_count", {
                      count: sync.feeds.length,
                    })}
                  </span>
                )}
              </div>
              {sync?.status === "ready" ? (
                <div className="divide-y divide-border/50 border-t border-border/50">
                  {sync.fields.map((field) => {
                    const draft = pluginFieldDrafts[sync.pluginId]?.[field.id] ?? {
                      mode: "keep" as const,
                      value: "",
                    };
                    const enabled = draft.mode === "set";
                    const inputId = `folder-override-plugin-${sync.pluginId}-${field.id}`;
                    return (
                      <div
                        key={field.id}
                        data-override-row={field.label}
                        data-plugin-id={sync.pluginId}
                        data-plugin-field={field.id}
                        className="flex flex-col gap-2.5 px-3.5 py-3 md:px-4"
                      >
                        <div className="flex min-w-0 items-start justify-between gap-3 max-md:flex-wrap max-md:gap-y-2">
                          <div className="min-w-0">
                            <label
                              htmlFor={field.type === "select" ? undefined : inputId}
                              className={rowLabelClass}
                            >
                              {field.label}
                              {field.required && (
                                <span className="text-destructive"> *</span>
                              )}
                            </label>
                            {field.help && (
                              <div className="mt-0.5 max-w-[360px] text-xs leading-relaxed text-muted-foreground max-md:max-w-none">
                                {field.help}
                              </div>
                            )}
                          </div>
                          <PillChoiceGroup<PluginFieldMode>
                            ariaLabel={field.label}
                            value={draft.mode}
                            onChange={(mode) =>
                              setPluginFieldMode(sync, field, mode)
                            }
                            options={[
                              {
                                value: "keep",
                                label: t("feeds.bulk_keep_unchanged"),
                              },
                              {
                                value: "set",
                                label: t("feeds.folder_overrides_set_value"),
                              },
                            ]}
                          />
                        </div>
                        {enabled && (
                          <SyncFeedFieldControl
                            field={field}
                            value={draft.value}
                            inputId={inputId}
                            allowEmptyOption
                            emptyOptionLabel={t(
                              "feeds.folder_overrides_plugin_empty_value",
                            )}
                            onChange={(next) =>
                              setPluginFieldValue(
                                sync.pluginId,
                                field.id,
                                next,
                              )
                            }
                          />
                        )}
                      </div>
                    );
                  })}
                </div>
              ) : sync ? (
                <div
                  data-testid={`folder-override-plugin-${sync.pluginId}-notice`}
                  className="border-t border-border/50 px-3.5 py-3 text-xs leading-relaxed text-muted-foreground md:px-4"
                >
                  {sync.status === "loading"
                    ? t("feeds.folder_overrides_plugin_loading", {
                        plugin: sync.name,
                      })
                    : sync.status === "no-fields"
                      ? t("feeds.folder_overrides_plugin_no_fields", {
                          plugin: sync.name,
                        })
                      : t("feeds.folder_overrides_plugin_unavailable", {
                          plugin: sync.name,
                        })}
                </div>
              ) : null}
              {panelGroup && panelGroup.panels.length > 0 && (
                <div className="divide-y divide-border/50 border-t border-border/50">
                  {panelGroup.panels.map((contribution) => (
                    <div
                      key={contribution.id}
                      className="px-3.5 py-3 md:px-4"
                      data-testid={`folder-override-plugin-panel-${contribution.id}`}
                    >
                      <PluginDeclarativePanel
                        plugin={panelGroup.pluginId}
                        loadAction={contribution.action}
                        surface="folder.edit"
                        selection={folderPluginSelection}
                      />
                    </div>
                  ))}
                </div>
              )}
            </section>
          );
        })
      )}
    </div>
  );

  const paneContent =
    section === "ai"
      ? aiPane
      : section === "reading"
        ? readingNetworkPane
        : pluginsPane;
  const sectionLabel = t(SECTION_LABEL_KEYS[section]);

  const errorBanner = error ? (
    <div
      role="alert"
      className="flex items-start gap-2 rounded-[10px] border border-destructive/25 bg-destructive/10 px-3 py-2 text-[12.5px] leading-normal text-destructive"
    >
      <AlertCircle className="mt-0.5 size-3.5 shrink-0" aria-hidden="true" />
      <span>{error}</span>
    </div>
  ) : null;

  const hint = (
    <p className="text-[11.5px] leading-relaxed text-muted-foreground">
      {t("feeds.folder_overrides_hint", { count: feeds.length })}
    </p>
  );

  const cancelButton = (
    <button
      type="button"
      onClick={() => onOpenChange(false)}
      className="h-9 rounded-[9px] border border-border bg-card px-4 text-[13.5px] font-medium text-foreground transition-colors hover:bg-secondary/60 max-md:h-[42px] max-md:w-[92px]"
    >
      {t("actions.cancel")}
    </button>
  );

  const saveButton = (
    <button
      type="submit"
      disabled={saveDisabled}
      className="h-9 rounded-[9px] bg-primary px-4 text-[13.5px] font-semibold text-primary-foreground transition-colors hover:bg-primary/90 disabled:cursor-not-allowed disabled:opacity-50 max-md:h-[42px] max-md:flex-1"
    >
      {pending ? t("settings.saving") : t("actions.save")}
    </button>
  );

  const mobileContent = (
    <div className="safe-area-inset flex h-full min-h-0 w-full flex-1 flex-col bg-background">
      <div className="flex shrink-0 items-center gap-2 pb-1.5 pl-4 pr-3 pt-3.5">
        <DialogTitle className="shrink-0 text-xs font-medium tracking-[0.02em] text-muted-foreground">
          {t("feeds.folder_overrides_menu")}
        </DialogTitle>
        <span
          aria-live="polite"
          className="min-w-0 flex-1 truncate text-[11px] text-muted-foreground"
        >
          {statusText}
        </span>
        {closeButton}
      </div>
      <div className="shrink-0 px-4 pb-3.5 pt-0.5">{mobileIdentityBlock}</div>
      <nav
        role="tablist"
        aria-label={t("feeds.edit_sections_label")}
        className="mx-3.5 mb-3 flex shrink-0 gap-0.5 rounded-[11px] bg-secondary/60 p-[3px]"
      >
        {SECTION_ORDER.map((id) => {
          const active = section === id;
          return (
            <button
              key={id}
              type="button"
              role="tab"
              aria-selected={active}
              onClick={() => setSection(id)}
              className={cn(
                "flex min-h-8 min-w-0 flex-1 items-center justify-center rounded-lg px-2 py-1 text-center text-[11.5px] leading-[1.15] transition-colors",
                active
                  ? "bg-card font-semibold text-foreground shadow-nf-sm ring-1 ring-border/40"
                  : "text-muted-foreground",
              )}
            >
              <span className="min-w-0">{t(SECTION_LABEL_KEYS[id])}</span>
            </button>
          );
        })}
      </nav>
      <div className="flex min-h-0 flex-1 flex-col gap-3 overflow-y-auto px-3.5 pb-[22px]">
        {errorBanner}
        {hint}
        {paneContent}
      </div>
      <div className="flex shrink-0 items-center gap-2 border-t border-border/60 bg-card px-3.5 py-2.5">
        {cancelButton}
        {saveButton}
      </div>
    </div>
  );

  const desktopContent = (
    <div className="flex h-full min-h-0 w-full flex-1">
      <aside className="flex w-[200px] shrink-0 flex-col border-r border-border/60 bg-secondary/40 px-2.5 pb-3 pt-3.5">
        <DialogTitle className="px-2 pb-3 pt-1 text-[12.5px] font-medium tracking-[0.02em] text-muted-foreground">
          {t("feeds.folder_overrides_menu")}
        </DialogTitle>
        {railIdentityBlock}
        <nav
          aria-label={t("feeds.edit_sections_label")}
          className="flex flex-col gap-0.5"
        >
          {SECTION_ORDER.map((id) => {
            const Icon = SECTION_ICONS[id];
            const active = section === id;
            return (
              <button
                key={id}
                type="button"
                aria-current={active ? "true" : undefined}
                onClick={() => setSection(id)}
                className={cn(
                  "flex h-8 w-full items-center gap-[9px] rounded-lg px-2.5 text-left text-[13.5px] transition-colors",
                  active
                    ? "bg-item-active font-semibold text-foreground"
                    : "text-muted-foreground hover:bg-item-hover hover:text-foreground",
                )}
              >
                <Icon
                  className="size-[15px] shrink-0"
                  aria-hidden="true"
                  strokeWidth={1.7}
                />
                <span className="truncate">{t(SECTION_LABEL_KEYS[id])}</span>
              </button>
            );
          })}
        </nav>
        <div className="flex-1" />
      </aside>
      <section className="flex min-h-0 min-w-0 flex-1 flex-col">
        <header className="flex h-14 shrink-0 items-center justify-between gap-3 border-b border-border/60 bg-background pl-[22px] pr-3.5">
          <div className="flex min-w-0 items-center gap-2">
            <h2 className="shrink-0 text-[15.5px] font-semibold tracking-[-0.005em] text-foreground">
              {sectionLabel}
            </h2>
            <span
              aria-live="polite"
              className="min-w-0 truncate text-[11.5px] text-muted-foreground"
            >
              {statusText}
            </span>
          </div>
          {closeButton}
        </header>
        <div className="flex min-h-0 flex-1 flex-col gap-3.5 overflow-y-auto px-5 pb-[18px] pt-[18px]">
          {errorBanner}
          {hint}
          {paneContent}
        </div>
        <footer className="flex min-h-[60px] shrink-0 items-center justify-end gap-2 border-t border-border/60 bg-background px-5 py-3">
          {cancelButton}
          {saveButton}
        </footer>
      </section>
    </div>
  );

  // ---------- 二次确认层：按当前真实值计算会改变的订阅与字段 ----------

  const confirmSummary = t("feeds.folder_overrides_confirm_summary", {
    changed: diff.changed.length,
    total: feeds.length,
  });
  const confirmSaveDisabled = pending || diff.changedIds.length === 0;

  const confirmGroups = [
    {
      key: "custom",
      labelKey: "feeds.folder_overrides_changed_custom",
      items: diff.hasCustom,
    },
    {
      key: "other",
      labelKey: "feeds.folder_overrides_changed_other",
      items: diff.other,
    },
  ].filter((group) => group.items.length > 0);

  const confirmCloseButton = (
    <button
      type="button"
      onClick={() => setConfirmOpen(false)}
      disabled={pending}
      aria-label={t("entry.close")}
      title={t("entry.close")}
      className="flex size-8 shrink-0 items-center justify-center rounded-lg text-muted-foreground transition-colors hover:bg-item-hover hover:text-foreground disabled:cursor-not-allowed disabled:opacity-50"
    >
      <X className="size-[17px]" aria-hidden="true" />
    </button>
  );

  const confirmHeader = (
    <header
      className={cn(
        "flex shrink-0 items-start gap-3 border-b border-border/60 px-5 py-4",
        isMobile && "pl-4 pr-3 pt-3.5",
      )}
    >
      <div className="flex size-[38px] shrink-0 items-center justify-center rounded-[11px] border border-border/60 bg-secondary/60 text-foreground shadow-nf-sm">
        <FolderCog className="size-[18px]" strokeWidth={1.7} aria-hidden="true" />
      </div>
      <div className="min-w-0 flex-1">
        <div className="flex items-start justify-between gap-3">
          <DialogTitle className="text-[15.5px] font-semibold leading-[1.3] tracking-[-0.005em] text-foreground">
            {t("feeds.folder_overrides_confirm_title")}
          </DialogTitle>
          {confirmCloseButton}
        </div>
        <p className="mt-1 text-[12px] leading-relaxed text-muted-foreground tabular-nums">
          {confirmSummary}
        </p>
      </div>
    </header>
  );

  const confirmList = (
    <div
      className={cn(
        "min-h-0 flex-1 overflow-y-auto px-5 py-3.5",
        isMobile && "px-3.5 py-3",
      )}
    >
      {diff.changed.length === 0 ? (
        <div className="flex flex-col items-center justify-center gap-1.5 px-4 py-10 text-center">
          <div className="flex size-9 items-center justify-center rounded-full bg-secondary/70 text-muted-foreground">
            <AlertCircle className="size-4" aria-hidden="true" />
          </div>
          <p className="text-[13px] font-medium text-foreground">
            {t("feeds.folder_overrides_no_changes")}
          </p>
        </div>
      ) : (
        <div className="flex flex-col gap-3.5">
          {confirmGroups.map((group) => (
            <section key={group.key}>
              <div className="mb-1.5 px-0.5 text-xs font-semibold tracking-[0.03em] text-muted-foreground">
                {t(group.labelKey)}
              </div>
              <div
                className={cn(
                  cardClass,
                  "divide-y divide-border/50 px-3.5 py-1 md:px-4",
                )}
              >
                {group.items.map((item) => (
                  <div
                    key={item.feed.id}
                    data-confirm-feed={item.feed.id}
                    className="flex min-w-0 items-start gap-2.5 py-2.5"
                  >
                    <div className="flex size-8 shrink-0 items-center justify-center overflow-hidden rounded-[9px] border border-border/60 bg-secondary/40">
                      <FeedAvatar iconPath={item.feed.iconPath} size={18} />
                    </div>
                    <div className="min-w-0 flex-1">
                      <div className="flex min-w-0 items-center gap-2">
                        <span className="min-w-0 truncate text-[13.5px] font-medium text-foreground">
                          {item.feed.title}
                        </span>
                        {item.hasCustom && (
                          <span className="shrink-0 rounded-full border border-border/60 bg-secondary/60 px-1.5 py-0.5 text-[10px] font-medium leading-none text-muted-foreground">
                            {t("feeds.folder_overrides_has_custom")}
                          </span>
                        )}
                      </div>
                      <ul className="mt-1.5 flex flex-col gap-0.5">
                        {item.diffs.map((fieldDiff) => (
                          <li
                            key={fieldDiff.field}
                            data-diff-field={fieldDiff.field}
                            className="flex min-w-0 flex-wrap items-center gap-1 text-xs leading-relaxed"
                          >
                            {isPluginFieldDiff(fieldDiff) ? (
                              <>
                                <span className="shrink-0 text-muted-foreground">
                                  {fieldDiff.label}
                                  {t("feeds.folder_overrides_diff_colon")}
                                </span>
                                <span className="min-w-0 whitespace-pre-wrap break-words text-muted-foreground">
                                  {fieldDiff.before === ""
                                    ? t("feeds.folder_overrides_plugin_empty_value")
                                    : fieldDiff.before}
                                </span>
                                <ArrowRight
                                  className="size-3 shrink-0 text-muted-foreground"
                                  aria-hidden="true"
                                />
                                <span className="min-w-0 whitespace-pre-wrap break-words font-medium text-foreground">
                                  {fieldDiff.after === ""
                                    ? t("feeds.folder_overrides_plugin_empty_value")
                                    : fieldDiff.after}
                                </span>
                              </>
                            ) : (
                              <>
                                <span className="shrink-0 text-muted-foreground">
                                  {fieldDiff.labelKey === "feeds.feed_badge_change_visibility"
                                    ? t(fieldDiff.labelKey, {
                                        label:
                                          badgeCatalog.find(
                                            (entry) =>
                                              entry.key ===
                                              (fieldDiff.label ?? fieldDiff.field.replace(/^badgeVisibility:/, "")),
                                          )?.label ??
                                          fieldDiff.label ??
                                          "",
                                      })
                                    : fieldDiff.label ?? t(fieldDiff.labelKey)}
                                  {t("feeds.folder_overrides_diff_colon")}
                                </span>
                                <span className="min-w-0 break-words text-muted-foreground">
                                  {fieldDiff.beforeText ?? t(fieldDiff.beforeKey)}
                                </span>
                                <ArrowRight
                                  className="size-3 shrink-0 text-muted-foreground"
                                  aria-hidden="true"
                                />
                                <span className="min-w-0 break-words font-medium text-foreground">
                                  {fieldDiff.afterText ?? t(fieldDiff.afterKey)}
                                </span>
                              </>
                            )}
                          </li>
                        ))}
                      </ul>
                    </div>
                  </div>
                ))}
              </div>
            </section>
          ))}
        </div>
      )}
    </div>
  );

  const confirmBackButton = (
    <button
      type="button"
      onClick={() => setConfirmOpen(false)}
      disabled={pending}
      className="h-9 rounded-[9px] border border-border bg-card px-4 text-[13.5px] font-medium text-foreground transition-colors hover:bg-secondary/60 disabled:cursor-not-allowed disabled:opacity-50 max-md:h-[42px] max-md:w-[92px]"
    >
      {t("feeds.folder_overrides_confirm_back")}
    </button>
  );

  const confirmActionButton = (
    <button
      type="button"
      onClick={handleConfirmSubmit}
      disabled={confirmSaveDisabled}
      className="h-9 rounded-[9px] bg-primary px-4 text-[13.5px] font-semibold text-primary-foreground transition-colors hover:bg-primary/90 disabled:cursor-not-allowed disabled:opacity-50 max-md:h-[42px] max-md:flex-1"
    >
      {pending
        ? t("settings.saving")
        : t("feeds.folder_overrides_confirm_action")}
    </button>
  );

  const confirmFooter = (
    <footer
      className={cn(
        "flex min-h-[60px] shrink-0 items-center justify-end gap-2 border-t border-border/60 bg-background px-5 py-3",
        isMobile && "px-3.5 py-2.5",
      )}
    >
      {confirmBackButton}
      {confirmActionButton}
    </footer>
  );

  return (
    <>
      <Dialog open={open} onOpenChange={handleMainOpenChange}>
        <DialogContent
          onInteractOutside={guardMainOutside}
          onEscapeKeyDown={guardMainEscape}
          className={cn(
            "gap-0 overflow-hidden p-0",
            isMobile
              ? "!inset-0 !translate-x-0 !translate-y-0 h-dvh max-h-none w-full max-w-none rounded-none border-0 bg-background shadow-none"
              : "h-[560px] max-h-[calc(100dvh-40px)] w-[800px] max-w-[calc(100vw-32px)] rounded-3xl border border-border/70 bg-background shadow-nf-md",
          )}
        >
          <form
            onSubmit={handleSubmit}
            className="flex h-full min-h-0 w-full min-w-0 flex-col"
          >
            {isMobile ? mobileContent : desktopContent}
          </form>
        </DialogContent>
      </Dialog>

      <Dialog open={confirmOpen} onOpenChange={handleConfirmOpenChange}>
        <DialogContent
          className={cn(
            "flex flex-col gap-0 overflow-hidden p-0",
            isMobile
              ? "safe-area-inset !inset-0 !translate-x-0 !translate-y-0 h-dvh max-h-none w-full max-w-none rounded-none border-0 bg-background shadow-none"
              : "max-h-[calc(100dvh-40px)] w-[560px] max-w-[calc(100vw-32px)] rounded-3xl border border-border/70 bg-background shadow-nf-md",
          )}
        >
          {confirmHeader}
          {confirmList}
          {confirmFooter}
        </DialogContent>
      </Dialog>
    </>
  );
}
