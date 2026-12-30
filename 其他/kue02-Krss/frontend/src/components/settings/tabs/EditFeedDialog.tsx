import { useState, useEffect, useMemo, useRef, useCallback, type ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { useQueryClient } from "@tanstack/react-query";
import {
  Dialog,
  DialogContent,
  DialogTitle,
} from "@/components/ui/dialog";
import { Button } from "@heroui/react";
import {
  useMoveFeedToFolder,
  useUpdateFeed,
  useUpdateFeedAI,
  useUpdateFeedIconBadgeOverrides,
} from "@/hooks/useFeeds";
import { useFolders } from "@/hooks/useFolders";
import { useFeedStats } from "@/hooks/useFeedStats";
import { useFilters, useFilterMutations } from "@/hooks/useFilters";
import { useUnreadCounts } from "@/hooks/useEntries";
import {
  openFilterEditorForFeed,
  useFilterEditorStore,
} from "@/stores/filter-editor-store";
import { copyToClipboard } from "@/stores/toast-store";
import { useUpdateFeedProxy, useProxySources } from "@/hooks/useProxySources";
import { formatRelativeTime } from "@/lib/date-utils";
import { InfoHint } from "@/components/settings/settings-primitives";
import { buildFeedFolderOptions } from "@/lib/feed-folder-options";
import { FeedFolderTreeSelect } from "./FeedFolderTreeSelect";
import { getFeedArticleMode } from "@/lib/article-mode";
import {
  describeActions,
  describeConditions,
  type FilterRule,
  type FilterWritePayload,
} from "@/types/filters";
import { TriStateControl } from "@/components/ui/tri-state-control";
import { PillChoiceGroup } from "@/components/ui/pill-choice-group";
import { HeroSwitch } from "@/components/ui/hero-switch";
import { FeedAvatar } from "@/components/ui/feed-avatar";
import { FeedBadgeCatalogIcon } from "@/components/feed/FeedBadgeCatalogIcon";
import {
  buildFeedBadgeCatalog,
  feedBadgeOverridesEqual,
  normalizeFeedBadgeOverrides,
  patchFeedBadgeOverrides,
} from "@/lib/feed-badges";
import { ProxyEffectiveLine } from "@/components/settings/ProxyEffectiveLine";
import { MCPSubscriptionWizard } from "@/components/settings/tabs/MCPSubscriptionWizard";
import { AreaEntry } from "@/plugins/AreaHost";
import { fitsAreaSelection } from "@/plugins/area-selection";
import { matchesPanel, normalizeMatch } from "@/plugins/panelSpec";
import { SandboxFrame } from "@/plugins/SandboxFrame";
import { PluginIcon } from "@/plugins/icons";
import { isPluginIconName } from "@/plugins/icon-names";
import { fetchPlugins } from "@/plugins/api";
import { useAreaContributions } from "@/plugins/useAreas";
import { useContributions } from "@/plugins/useContributions";
import type { AreaContribution } from "@/plugins/areas";
import type {
  PluginContribution,
  PluginMeta,
  SyncFeedField,
} from "@/plugins/types";
import { SyncFeedFieldControl } from "@/components/settings/SyncFeedFieldControl";
import { fieldShowsInEdit } from "@/plugins/syncFields";
import { useIsMobile } from "@/hooks/useIsMobile";
import { cn } from "@/lib/utils";
import {
  BookOpen,
  Check,
  ChevronDown,
  ChevronUp,
  Copy,
  Globe,
  ListFilter,
  Pencil,
  Plus,
  Puzzle,
  Settings,
  Sparkles,
  X,
} from "lucide-react";
import type {
  Feed,
  FeedArticleMode,
  FeedIconBadgeOverrides,
  FeedIconBadgeScope,
  FeedIconBadgeVisibility,
  ProxyEffective,
  ProxyMode,
} from "@/types/api";
import {
  ApiError,
  getFeedMergePreview,
  mergeFeed,
  refreshFeeds,
  updateFeedUrl,
  type FeedMergePreview,
} from "@/api";

const SUMMARY_PROMPT_REMINDER_MAX_LENGTH = 2000;

/** 订阅地址只接受 http/https 且要有主机名（与后端 UpdateURL 的校验口径一致）。 */
function isValidFeedUrl(value: string): boolean {
  try {
    const parsed = new URL(value);
    return (
      (parsed.protocol === "http:" || parsed.protocol === "https:") &&
      parsed.hostname.length > 0
    );
  } catch {
    return false;
  }
}

/** 左栏/移动端身份块里的域名：优先 siteUrl，取不到再退回订阅地址，去掉 www. 前缀。 */
function feedDomain(feed: Feed | null): string | null {
  if (!feed) return null;
  for (const raw of [feed.siteUrl, feed.url]) {
    if (!raw) continue;
    try {
      const host = new URL(raw).hostname.replace(/^www\./i, "");
      if (host) return host;
    } catch {
      // 非法地址忽略，继续尝试下一个来源
    }
  }
  return null;
}

type EditSection =
  | "general"
  | "rules"
  | "ai"
  | "reading"
  | "network"
  | "plugins";

const SECTION_ORDER: EditSection[] = [
  "general",
  "rules",
  "ai",
  "reading",
  "network",
  "plugins",
];

const SECTION_ICONS: Record<EditSection, typeof Settings> = {
  general: Settings,
  rules: ListFilter,
  ai: Sparkles,
  reading: BookOpen,
  network: Globe,
  plugins: Puzzle,
};

const SECTION_LABEL_KEYS: Record<EditSection, string> = {
  general: "feeds.edit_section_general",
  rules: "feeds.edit_section_rules",
  ai: "feeds.edit_section_ai",
  reading: "feeds.edit_section_reading",
  network: "feeds.edit_section_network",
  plugins: "feeds.edit_section_plugins",
};

/**
 * 行内启停规则时提交的完整 payload —— 与 AutomationSettings.tsx 的 toWritePayload 等价。
 * 必须回填 scopeIds / contentTypes / icon 等可选字段：后端 Update 会覆盖写，
 * 少带任何一项都会把原规则的多选范围或视图属性清掉。
 */
function toFilterWritePayload(
  rule: FilterRule,
  position: number,
): FilterWritePayload {
  return {
    name: rule.name,
    enabled: rule.enabled,
    position,
    kind: rule.kind === "view" ? "view" : "rule",
    scopeType: rule.scopeType,
    scopeId: rule.scopeId,
    scopeIds: rule.scopeIds,
    contentTypes: rule.contentTypes,
    icon: rule.icon,
    conditions: rule.conditions ?? [],
    actions: rule.actions ?? {},
  };
}

/** 卡片容器（纸白底 + 发丝边 + 14px 圆角 + 柔影），对齐设计稿 docs/design/edit-feed。 */
const cardClass =
  "rounded-[14px] border border-border/60 bg-card shadow-nf-sm max-md:rounded-[13px]";

/** 设置行：左标签右控件，行高 ≥ 52px，行间发丝线由父级 divide-y 提供。 */
const rowClass =
  "flex min-h-[52px] items-center justify-between gap-4 py-2.5 max-md:min-h-[50px] max-md:gap-3";

const rowLabelClass = "text-[13.5px] font-medium text-foreground";

const fieldLabelClass =
  "text-[12.5px] font-semibold tracking-[0.005em] text-foreground/85";

const fieldClass =
  "h-10 w-full rounded-[10px] border border-border bg-card px-3 text-[13.5px] text-foreground " +
  "outline-none transition-[border-color,box-shadow] placeholder:text-muted-foreground/60 " +
  "focus:border-foreground/25 focus:ring-[3px] focus:ring-foreground/10";

const hintClass = "text-xs leading-relaxed text-muted-foreground";

interface EditFeedDialogProps {
  feed: Feed | null;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

export function EditFeedDialog({
  feed,
  open,
  onOpenChange,
}: EditFeedDialogProps) {
  const { t, i18n } = useTranslation();
  const isMobile = useIsMobile();
  const [section, setSection] = useState<EditSection>("general");
  const [title, setTitle] = useState("");
  const [folderId, setFolderId] = useState("");
  const [summaryPromptReminder, setSummaryPromptReminder] = useState("");
  // 继承规则卡默认展开；切换订阅时复位
  const [inheritedRulesOpen, setInheritedRulesOpen] = useState(true);
  const [url, setUrl] = useState("");
  // 地址默认只读展示，点「修改」后才可编辑（并显示下方说明）
  const [urlEditing, setUrlEditing] = useState(false);
  const [urlSubmitting, setUrlSubmitting] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // 改地址撞车时先挂住另一侧订阅，弹内联确认合并（不再嵌一层弹窗，免得 z-index 打架）
  const [mergePreview, setMergePreview] = useState<FeedMergePreview | null>(null);
  const [isMerging, setIsMerging] = useState(false);
  // 防合并按钮极快双击重复 POST（第二次源已删会报错），state 在同一 tick 内不可靠，用 ref 卡
  const mergingRef = useRef(false);
  const [autoTranslate, setAutoTranslate] = useState<boolean | null>(null);
  const [autoSummary, setAutoSummary] = useState<boolean | null>(null);
  // 质量打分覆盖（issue #12）：三态 null=跟随全局类型范围 / true=开 / false=关
  const [qualityAutoScore, setQualityAutoScore] = useState<boolean | null>(null);
  const [articleMode, setArticleMode] = useState<FeedArticleMode | null>(null);
  // R18 内容标记：该订阅条目在列表/预览里整卡模糊（详情仍清晰）
  const [r18, setR18] = useState(false);
  // 14 批：代理覆盖（三态）+ 保存后回显的实际生效结果
  const [proxyMode, setProxyMode] = useState<ProxyMode>("inherit");
  const [proxySaving, setProxySaving] = useState(false);
  const [effective, setEffective] = useState<ProxyEffective | null>(null);
  // 订阅图标角标覆盖（即时保存，nil 表示全部跟随全局）
  const [badgeOverrides, setBadgeOverrides] =
    useState<FeedIconBadgeOverrides | null>(null);
  // 来自插件：插件元信息（显示名/图标）+ 分组折叠状态（默认展开）
  const [pluginMetas, setPluginMetas] = useState<Record<string, PluginMeta>>({});
  // 插件目录是否已经返回（含失败回退）：用于判断同步源插件是否停用/缺失，未加载前不提前锁死
  const [pluginsLoaded, setPluginsLoaded] = useState(false);
  // 同步源额外字段当前值（字段 id → 文本；空串 = 清除）
  const [syncFieldValues, setSyncFieldValues] = useState<Record<string, string>>({});
  const [collapsedPluginGroups, setCollapsedPluginGroups] = useState<
    Record<string, boolean>
  >({});
  const badgeCatalog = useMemo(
    () => buildFeedBadgeCatalog(Object.values(pluginMetas), t),
    [pluginMetas, t],
  );
  const areaFeedEditContributions = useAreaContributions("feed.edit");
  const surfaceFeedEditContributions = useContributions("feed.edit");
  // 标题栏轻量保存反馈：保存中… / 短暂 已保存；失败走顶部错误条
  const [saveFeedback, setSaveFeedback] = useState<"idle" | "saving" | "saved">(
    "idle",
  );
  const updateFeed = useUpdateFeed();
  const updateFeedAI = useUpdateFeedAI();
  const updateFeedProxy = useUpdateFeedProxy();
  const updateFeedBadges = useUpdateFeedIconBadgeOverrides();
  const moveFeed = useMoveFeedToFolder();
  const queryClient = useQueryClient();
  const { data: foldersData } = useFolders();
  const folders = useMemo(() => foldersData ?? [], [foldersData]);
  const { data: unreadCounts } = useUnreadCounts();
  const { data: stats } = useFeedStats(feed?.id, open);
  const { data: filtersData, isLoading: rulesLoading } = useFilters();
  const allRules = useMemo(() => filtersData ?? [], [filtersData]);
  const { update: updateFilter } = useFilterMutations();
  const openEditRule = useFilterEditorStore((state) => state.openEdit);
  // 规则抽屉 portal 到 body，是 Radix 弹窗的兄弟节点：抽屉开着时点它/按 Esc 不能把编辑订阅弹窗关掉
  const childOverlayOpen = useFilterEditorStore((state) => state.open);
  // 16-14：MCP 订阅的取数配置走向导编辑模式（AI 栏不另起入口）
  const [mcpWizardOpen, setMcpWizardOpen] = useState(false);
  const isMCPFeed = feed?.sourceType === "mcp";
  // 同步源插件托管的订阅：标题 / 地址 / 额外字段都回写同步源，本地只保留展示设置。
  const isPluginSource = feed?.sourceType === "plugin";
  const syncPluginId = feed?.syncSource?.pluginId;
  const syncPlugin = isPluginSource && syncPluginId
    ? pluginMetas[syncPluginId]
    : undefined;
  const syncFields = useMemo(() => {
    if (!isPluginSource) return [];
    return (syncPlugin?.sync?.feedFields ?? []).filter(fieldShowsInEdit);
  }, [isPluginSource, syncPlugin]);
  // 通用插件生命周期：插件停用/不可用时远端字段只读保留，仅允许保存本地设置。
  const syncPluginUnavailable = Boolean(
    isPluginSource && pluginsLoaded && !syncPlugin?.enabled,
  );
  const syncPluginLabel =
    syncPlugin?.name ??
    feed?.syncSource?.label ??
    syncPluginId ??
    "";
  // 一览里拿这一条的实际生效结果（打开弹窗就能看到「来自：文件夹『技术』」，不用先保存一次）
  const { data: proxySources } = useProxySources(Boolean(feed));
  const reminderLength = Array.from(summaryPromptReminder).length;
  const reminderTooLong = reminderLength > SUMMARY_PROMPT_REMINDER_MAX_LENGTH;

  // 已保存到服务端的基准值：即时保存的每个 PUT/PATCH 都从这里取其它字段，避免并发互相覆盖
  const savedRef = useRef({
    title: "",
    folderId: "",
    summaryPromptReminder: "",
    url: "",
    syncFields: {} as Record<string, string>,
  });
  const titleDraftRef = useRef("");
  const promptDraftRef = useRef("");
  const urlDraftRef = useRef("");
  const syncFieldValuesRef = useRef<Record<string, string>>({});
  // 同步字段 dirty 标记：用户在本会话内改过的字段，后台最新 syncFields 不再覆盖其输入值
  const syncFieldDirtyRef = useRef<Record<string, boolean>>({});
  const syncFieldPendingRef = useRef<Record<string, boolean>>({});
  const syncFieldsRef = useRef<SyncFeedField[]>([]);
  syncFieldsRef.current = syncFields;
  const syncFieldUnavailableRef = useRef(false);
  syncFieldUnavailableRef.current = syncPluginUnavailable;
  // AI/R18 最近一次确认落库的值：串行队列下回滚只回到确认值，不回到可能已被覆盖的乐观旧值
  const aiSavedRef = useRef({
    autoTranslate: null as boolean | null,
    autoSummary: null as boolean | null,
    qualityAutoScore: null as boolean | null,
    articleMode: null as FeedArticleMode | null,
    isR18: false,
  });
  const badgeSavedRef = useRef<FeedIconBadgeOverrides | null>(null);
  const badgeDraftRef = useRef<FeedIconBadgeOverrides | null>(null);
  const activeFeedIdRef = useRef<string | null>(null);
  const initializedOpenRef = useRef(false);
  const sessionGenRef = useRef(0);
  // 串行写队列：名字/提示词 PUT 与文件夹 PATCH 按顺序落地，后一个执行时读最新 savedRef
  const writeQueueRef = useRef<Promise<void>>(Promise.resolve());
  const promptTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const pendingTitleRef = useRef<string | null>(null);
  const pendingPromptRef = useRef<string | null>(null);
  const folderReqSeqRef = useRef(0);
  const urlSubmittingRef = useRef(false);
  const savingCountRef = useRef(0);
  const failedDuringBatchRef = useRef(false);
  const savedFlashTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const titleCommitRef = useRef<(options?: { silent?: boolean }) => void>(() => {});
  const promptCommitRef = useRef<(options?: { silent?: boolean }) => void>(() => {});

  const clearSavedFlashTimer = useCallback(() => {
    if (savedFlashTimerRef.current) {
      clearTimeout(savedFlashTimerRef.current);
      savedFlashTimerRef.current = null;
    }
  }, []);

  const beginSave = useCallback(() => {
    clearSavedFlashTimer();
    if (savingCountRef.current === 0) failedDuringBatchRef.current = false;
    savingCountRef.current += 1;
    setSaveFeedback("saving");
  }, [clearSavedFlashTimer]);

  const endSave = useCallback(
    (ok: boolean, gen?: number) => {
      if (gen !== undefined && gen !== sessionGenRef.current) return;
      if (!ok) failedDuringBatchRef.current = true;
      savingCountRef.current = Math.max(0, savingCountRef.current - 1);
      if (savingCountRef.current > 0) return;
      if (failedDuringBatchRef.current) {
        setSaveFeedback("idle");
        return;
      }
      setSaveFeedback("saved");
      clearSavedFlashTimer();
      savedFlashTimerRef.current = setTimeout(() => {
        savedFlashTimerRef.current = null;
        setSaveFeedback("idle");
      }, 1800);
    },
    [clearSavedFlashTimer],
  );

  const enqueueWrite = useCallback(<T,>(task: () => Promise<T>): Promise<T> => {
    const run = writeQueueRef.current.then(task, task);
    writeQueueRef.current = run.then(
      () => undefined,
      () => undefined,
    );
    return run;
  }, []);

  // 同步源托管订阅的远端拒绝（含重复地址 / 嵌套规则等）由后端原样带 message，直接回显；
  // 其余情况保持主树通用失败文案，避免把底层异常细节裸露给本地 RSS 用户。
  const formatSaveError = useCallback(
    (err: unknown) => {
      if (isPluginSource && err instanceof ApiError && err.message) {
        return err.message;
      }
      return t("feeds.update_failed");
    },
    [isPluginSource, t],
  );

  // 只在打开弹窗 / 切换 feed.id 时初始化：即时保存会让 feeds 查询刷新，不能重置草稿或跳回常规分区
  useEffect(() => {
    if (!open) {
      initializedOpenRef.current = false;
      return;
    }
    if (!feed) return;
    if (initializedOpenRef.current && activeFeedIdRef.current === feed.id) {
      return;
    }
    initializedOpenRef.current = true;
    activeFeedIdRef.current = feed.id;
    sessionGenRef.current += 1;
    if (promptTimerRef.current) {
      clearTimeout(promptTimerRef.current);
      promptTimerRef.current = null;
    }
    clearSavedFlashTimer();
    savingCountRef.current = 0;
    failedDuringBatchRef.current = false;
    setSaveFeedback("idle");
    pendingTitleRef.current = null;
    pendingPromptRef.current = null;
    folderReqSeqRef.current = 0;
    urlSubmittingRef.current = false;
    const initialSyncFields: Record<string, string> = {};
    for (const [fieldId, fieldValue] of Object.entries(feed.syncFields ?? {})) {
      initialSyncFields[fieldId] = fieldValue ?? "";
    }
    syncFieldDirtyRef.current = {};
    syncFieldPendingRef.current = {};
    syncFieldValuesRef.current = initialSyncFields;
    setSyncFieldValues(initialSyncFields);
    const saved = {
      title: feed.title,
      folderId: feed.folderId ?? "",
      summaryPromptReminder: feed.summaryPromptReminder ?? "",
      url: feed.url,
      syncFields: { ...initialSyncFields },
    };
    savedRef.current = saved;
    aiSavedRef.current = {
      autoTranslate: feed.autoTranslate ?? null,
      autoSummary: feed.autoSummary ?? null,
      qualityAutoScore: feed.qualityAutoScore ?? null,
      articleMode: getFeedArticleMode(feed),
      isR18: feed.isR18 ?? false,
    };
    titleDraftRef.current = saved.title;
    promptDraftRef.current = saved.summaryPromptReminder;
    urlDraftRef.current = saved.url;
    setSection("general");
    setTitle(saved.title);
    setFolderId(saved.folderId);
    setInheritedRulesOpen(true);
    setSummaryPromptReminder(saved.summaryPromptReminder);
    setUrl(saved.url);
    setUrlEditing(false);
    setUrlSubmitting(false);
    setAutoTranslate(feed.autoTranslate ?? null);
    setAutoSummary(feed.autoSummary ?? null);
    setQualityAutoScore(feed.qualityAutoScore ?? null);
    setArticleMode(getFeedArticleMode(feed));
    setR18(feed.isR18 ?? false);
    setProxyMode(feed.proxyMode ?? "inherit");
    setProxySaving(false);
    const initialBadgeOverrides = normalizeFeedBadgeOverrides(
      feed.iconBadgeOverrides,
    );
    badgeSavedRef.current = initialBadgeOverrides;
    badgeDraftRef.current = initialBadgeOverrides;
    setBadgeOverrides(initialBadgeOverrides);
    setCollapsedPluginGroups({});
    setEffective(null);
    setError(null);
    setMergePreview(null);
  }, [open, feed, clearSavedFlashTimer]);

  // 文件夹下拉：与当前订阅同内容类型的全部文件夹，保留完整父子层级并缩进
  const folderOptions = useMemo(
    () => buildFeedFolderOptions(folders, feed?.type, t("feeds.no_folder")),
    [folders, feed?.type, t],
  );

  // 插件显示名/图标：从插件清单取，失败或无匹配时展示时回退 pluginId
  useEffect(() => {
    if (!open) return;
    let cancelled = false;
    setPluginsLoaded(false);
    fetchPlugins()
      .then((list) => {
        if (cancelled) return;
        const map: Record<string, PluginMeta> = {};
        for (const plugin of list) map[plugin.id] = plugin;
        setPluginMetas(map);
        setPluginsLoaded(true);
      })
      .catch(() => {
        if (!cancelled) {
          setPluginMetas({});
          // 目录拉取失败不等同于插件被停用：不锁死字段，等下次打开重新拉取
          setPluginsLoaded(false);
        }
      });
    return () => {
      cancelled = true;
    };
  }, [open]);

  // 同步源额外字段初始值：订阅当前值 > 插件声明缺省值 > 空串（声明字段在目录落地后补齐缺省）。
  // 用户改过的 dirty 字段不参与兜底；未改字段的最新值由下面的会话内合并 effect 同步。
  useEffect(() => {
    if (!feed) return;
    setSyncFieldValues((prev) => {
      const next: Record<string, string> = { ...prev };
      let changed = false;
      for (const field of syncFields) {
        if (syncFieldDirtyRef.current[field.id]) continue;
        if (next[field.id] === undefined) {
          next[field.id] = feed.syncFields?.[field.id] ?? field.default ?? "";
          changed = true;
        }
      }
      if (changed) syncFieldValuesRef.current = next;
      return changed ? next : prev;
    });
  }, [syncFields, feed]);

  // 同一打开会话内 feed prop 更新：只合并用户尚未改过的 syncFields；已 dirty 的字段保留输入值，
  // 最新 syncFields 没有值（undefined）时沿用当前值（初始化时已取当前值或声明缺省）。
  useEffect(() => {
    if (!feed || !initializedOpenRef.current || activeFeedIdRef.current !== feed.id) {
      return;
    }
    setSyncFieldValues((prev) => {
      let changed = false;
      const next: Record<string, string> = { ...prev };
      for (const field of syncFields) {
        if (syncFieldDirtyRef.current[field.id]) continue;
        const latest = feed.syncFields?.[field.id];
        if (latest !== undefined) {
          savedRef.current = {
            ...savedRef.current,
            syncFields: {
              ...savedRef.current.syncFields,
              [field.id]: latest,
            },
          };
          if (next[field.id] !== latest) {
            next[field.id] = latest;
            changed = true;
          }
        }
      }
      if (changed) syncFieldValuesRef.current = next;
      return changed ? next : prev;
    });
  }, [feed, syncFields]);

  const feedIdForPlugins = feed?.id == null ? "" : String(feed.id);
  const feedUrlForPlugins = feed?.url;
  const feedTypeForPlugins = feed?.type;

  // 来自插件：把统一 area 贡献与旧轨自定义页面贡献按 pluginId 合并成同一个插件分组，组内按 order/id 排序
  const pluginGroups = useMemo(() => {
    const groups = new Map<
      string,
      {
        areas: AreaContribution[];
        surfaces: PluginContribution[];
        syncFields: SyncFeedField[];
      }
    >();
    const ensure = (pluginId: string) => {
      let group = groups.get(pluginId);
      if (!group) {
        group = { areas: [], surfaces: [], syncFields: [] };
        groups.set(pluginId, group);
      }
      return group;
    };
    // area 与 surface 都按当前订阅过滤后再分组：不命中的贡献不渲染外层包裹、不计入分组计数
    const selection = feedIdForPlugins ? { feedIds: [feedIdForPlugins] } : { feedIds: [] };
    const panelEntry = feedIdForPlugins
      ? {
          id: feedIdForPlugins,
          feedId: feedIdForPlugins,
          url: feedUrlForPlugins,
          contentType: feedTypeForPlugins,
        }
      : null;
    for (const contribution of areaFeedEditContributions) {
      if (!contribution.plugin || contribution.visible === false) continue;
      if (!fitsAreaSelection(contribution, selection)) continue;
      ensure(contribution.plugin).areas.push(contribution);
    }
    for (const contribution of surfaceFeedEditContributions) {
      if (!contribution.plugin || !contribution.page || !panelEntry) continue;
      if (
        !matchesPanel(
          normalizeMatch(contribution.matchSpec ?? contribution.match),
          panelEntry,
        )
      ) {
        continue;
      }
      ensure(contribution.plugin).surfaces.push(contribution);
    }
    // 同步源额外字段并入所属插件的分组（已有 area/surface 贡献时合并到同一张卡片）
    if (isPluginSource && syncPluginId && syncFields.length > 0) {
      ensure(syncPluginId).syncFields = syncFields;
    }
    return [...groups.entries()]
      .map(([pluginId, group]) => ({
        pluginId,
        entries: [
          ...group.areas.map((contribution) => ({
            kind: "area" as const,
            id: contribution.id,
            order: contribution.order ?? 0,
            contribution,
          })),
          ...group.surfaces.map((contribution) => ({
            kind: "surface" as const,
            id: contribution.id,
            order: contribution.order ?? 0,
            contribution,
          })),
          ...(group.syncFields.length > 0
            ? [
                {
                  kind: "sync" as const,
                  id: "sync-fields",
                  order: 0,
                },
              ]
            : []),
        ].sort(
          (a, b) =>
            a.order - b.order ||
            a.id.localeCompare(b.id) ||
            a.kind.localeCompare(b.kind),
        ),
      }))
      .sort((a, b) => a.pluginId.localeCompare(b.pluginId));
  }, [
    areaFeedEditContributions,
    surfaceFeedEditContributions,
    feedIdForPlugins,
    feedUrlForPlugins,
    feedTypeForPlugins,
    isPluginSource,
    syncPluginId,
    syncFields,
  ]);

  const folderById = useMemo(() => {
    const map = new Map<string, (typeof folders)[number]>();
    for (const folder of folders) map.set(folder.id, folder);
    return map;
  }, [folders]);

  // 当前订阅所在文件夹 + 祖先链（继承规则按这条链判断文件夹范围是否命中）
  const ancestorFolderIds = useMemo(() => {
    const ids: string[] = [];
    const seen = new Set<string>();
    let current = feed?.folderId;
    while (current && !seen.has(current)) {
      seen.add(current);
      ids.push(current);
      current = folderById.get(current)?.parentId;
    }
    return ids;
  }, [feed?.folderId, folderById]);

  // 直接规则 = 规则（非视图）且范围 = 订阅、命中当前订阅（scopeId 或 scopeIds）
  const directRules = useMemo(() => {
    if (!feed) return [];
    return allRules
      .filter(
        (rule) =>
          (rule.kind ?? "rule") !== "view" &&
          rule.scopeType === "feed" &&
          (rule.scopeId === feed.id ||
            (rule.scopeIds ?? []).includes(feed.id)),
      )
      .sort((a, b) => a.position - b.position || a.id.localeCompare(b.id));
  }, [allRules, feed]);

  // 继承规则 = 规则（非视图）且范围 = 全部订阅，或文件夹范围命中当前订阅的文件夹/祖先链
  const inheritedRules = useMemo(() => {
    if (!feed) return [];
    const list: { rule: FilterRule; folderId?: string }[] = [];
    const sorted = [...allRules].sort(
      (a, b) => a.position - b.position || a.id.localeCompare(b.id),
    );
    for (const rule of sorted) {
      if ((rule.kind ?? "rule") === "view") continue;
      if (rule.scopeType === "all") {
        list.push({ rule });
        continue;
      }
      if (rule.scopeType !== "folder") continue;
      const scopeFolderIds = [rule.scopeId, ...(rule.scopeIds ?? [])].filter(
        (id): id is string => Boolean(id),
      );
      const matched = scopeFolderIds.find((id) =>
        ancestorFolderIds.includes(id),
      );
      if (matched) list.push({ rule, folderId: matched });
    }
    return list;
  }, [allRules, feed, ancestorFolderIds]);

  const handleNewRule = () => {
    if (!feed) return;
    openFilterEditorForFeed(feed, allRules, t("automation.rule_merged_note"));
  };

  const handleToggleRule = async (rule: FilterRule, enabled: boolean) => {
    if (updateFilter.isPending) return;
    setError(null);
    try {
      await updateFilter.mutateAsync({
        id: rule.id,
        payload: { ...toFilterWritePayload(rule, rule.position), enabled },
      });
    } catch {
      setError(t("feeds.update_failed"));
    }
  };

  // 没保存过就以一览里的生效结果为准（保存后由 PATCH 的回显覆盖它）
  const shownEffective =
    effective ??
    proxySources?.feeds.find((item) => item.id === feed?.id)?.effective ??
    null;

  // 52-3：名称清空 = 恢复默认名称（后端重新抓一次取 feed 标题，抓不到退可读域名名）。
  // 原先这里直接 `!title.trim()` 拦死，清空后保存按钮点不动。
  const isResetToDefault = open && title.trim() === "";

  const displayTitle = title.trim() || feed?.title || "";
  const domain = feedDomain(feed);
  const isConflict = Boolean(mergePreview?.target);

  // 与 SettingsModal 同一套子浮层守卫：规则抽屉开着时，点抽屉/按 Esc 不能关掉编辑订阅弹窗
  const guardOutsideDismiss = useCallback(
    (event: { preventDefault: () => void }) => {
      if (childOverlayOpen) event.preventDefault();
    },
    [childOverlayOpen],
  );
  const guardEscape = useCallback(
    (event: KeyboardEvent) => {
      const hasAlertDialog =
        typeof document !== "undefined" &&
        document.querySelector('[role="alertdialog"]') !== null;
      if (childOverlayOpen || hasAlertDialog) event.preventDefault();
    },
    [childOverlayOpen],
  );

  const commitTitle = useCallback(
    (options?: { silent?: boolean }) => {
      const currentFeed = feed;
      if (!currentFeed || syncPluginUnavailable) return;
      const trimmed = titleDraftRef.current.trim();
      const savedTitle = savedRef.current.title;
      if (trimmed === savedTitle) {
        if (titleDraftRef.current !== trimmed) {
          titleDraftRef.current = trimmed;
          setTitle(trimmed);
        }
        return;
      }
      if (pendingTitleRef.current === trimmed) return;
      const gen = sessionGenRef.current;
      const feedIdAtStart = currentFeed.id;
      pendingTitleRef.current = trimmed;
      if (!options?.silent) {
        setError(null);
        beginSave();
      }
      void enqueueWrite(async () => {
        // 执行时再读 savedRef：如果前面刚完成文件夹 PATCH，这里带的一定是最新已保存 folderId
        const base = savedRef.current;
        try {
          const result = await updateFeed.mutateAsync({
            id: feedIdAtStart,
            title: trimmed,
            folderId: base.folderId || undefined,
          });
          if (gen === sessionGenRef.current) {
            const current = savedRef.current;
            let nextSyncFields = current.syncFields;
            if (result.syncFields) {
              const merged: Record<string, string> = { ...current.syncFields };
              for (const [fieldId, fieldValue] of Object.entries(
                result.syncFields,
              )) {
                if (!syncFieldDirtyRef.current[fieldId]) {
                  merged[fieldId] = fieldValue ?? "";
                }
              }
              nextSyncFields = merged;
            }
            savedRef.current = {
              ...current,
              title: result.title,
              folderId: result.folderId ?? base.folderId,
              syncFields: nextSyncFields,
            };
            if (titleDraftRef.current.trim() === trimmed) {
              titleDraftRef.current = result.title;
              setTitle(result.title);
            }
            endSave(true, gen);
          }
        } catch (err) {
          if (gen === sessionGenRef.current) {
            setError(formatSaveError(err));
            endSave(false, gen);
          }
        } finally {
          if (pendingTitleRef.current === trimmed) pendingTitleRef.current = null;
        }
      });
    },
    [feed, syncPluginUnavailable, beginSave, enqueueWrite, updateFeed, endSave, formatSaveError],
  );
  titleCommitRef.current = commitTitle;

  const commitPrompt = useCallback(
    (options?: { silent?: boolean }) => {
      if (promptTimerRef.current) {
        clearTimeout(promptTimerRef.current);
        promptTimerRef.current = null;
      }
      const currentFeed = feed;
      if (!currentFeed) return;
      const draft = promptDraftRef.current;
      if (Array.from(draft).length > SUMMARY_PROMPT_REMINDER_MAX_LENGTH) return;
      if (draft === savedRef.current.summaryPromptReminder) return;
      if (pendingPromptRef.current === draft) return;
      const gen = sessionGenRef.current;
      const feedIdAtStart = currentFeed.id;
      pendingPromptRef.current = draft;
      if (!options?.silent) beginSave();
      void enqueueWrite(async () => {
        // 名字与提示词共用 PUT：执行时读最新 savedRef，确保不把刚保存的 title/folderId 覆盖掉
        const base = savedRef.current;
        try {
          const result = await updateFeed.mutateAsync({
            id: feedIdAtStart,
            title: base.title,
            folderId: base.folderId || undefined,
            summaryPromptReminder: draft,
          });
          if (gen === sessionGenRef.current) {
            const normalized = result.summaryPromptReminder ?? "";
            savedRef.current = {
              ...savedRef.current,
              summaryPromptReminder: normalized,
            };
            if (promptDraftRef.current === draft) {
              promptDraftRef.current = normalized;
              setSummaryPromptReminder(normalized);
            }
            endSave(true, gen);
          }
        } catch (err) {
          if (gen === sessionGenRef.current) {
            setError(formatSaveError(err));
            endSave(false, gen);
          }
        } finally {
          if (pendingPromptRef.current === draft) pendingPromptRef.current = null;
        }
      });
    },
    [feed, beginSave, enqueueWrite, updateFeed, endSave, formatSaveError],
  );
  promptCommitRef.current = commitPrompt;

  const commitSyncField = useCallback(
    (
      field: SyncFeedField,
      explicitValue?: string,
      options?: { silent?: boolean },
    ) => {
      const currentFeed = feed;
      if (!currentFeed || syncPluginUnavailable) return;
      if (!syncFieldDirtyRef.current[field.id]) return;
      if (syncFieldPendingRef.current[field.id]) return;
      const value =
        explicitValue ?? syncFieldValuesRef.current[field.id] ?? "";
      const baseline =
        savedRef.current.syncFields[field.id] ?? field.default ?? "";
      if (value === baseline) return;
      const declaredFields = syncFieldsRef.current;
      const submittedFields: Record<string, string> = {};
      for (const item of declaredFields) {
        submittedFields[item.id] =
          item.id === field.id
            ? value
            : (syncFieldValuesRef.current[item.id] ??
              savedRef.current.syncFields[item.id] ??
              item.default ??
              "");
      }
      const gen = sessionGenRef.current;
      const feedIdAtStart = currentFeed.id;
      syncFieldPendingRef.current[field.id] = true;
      if (!options?.silent) {
        setError(null);
        beginSave();
      }
      void enqueueWrite(async () => {
        // 执行时再读 savedRef / 草稿：与标题、摘要、文件夹共用串行队列，互不覆盖
        const base = savedRef.current;
        try {
          const result = await updateFeed.mutateAsync({
            id: feedIdAtStart,
            title: base.title,
            folderId: base.folderId || undefined,
            summaryPromptReminder: base.summaryPromptReminder,
            url: base.url,
            syncFields: submittedFields,
          });
          if (gen === sessionGenRef.current) {
            const returnedFields = result.syncFields
              ? { ...result.syncFields }
              : { ...submittedFields };
            savedRef.current = {
              ...savedRef.current,
              title: result.title ?? base.title,
              folderId: result.folderId ?? base.folderId,
              summaryPromptReminder:
                result.summaryPromptReminder ?? base.summaryPromptReminder,
              url: result.url ?? base.url,
              syncFields: returnedFields,
            };
            // 服务端可能归一字段值；只回填仍等于本次提交值的输入，避免覆盖提交期间继续编辑的草稿
            const currentValues = syncFieldValuesRef.current;
            const nextValues: Record<string, string> = { ...currentValues };
            let valuesChanged = false;
            for (const item of declaredFields) {
              const returned = returnedFields[item.id];
              if (
                returned !== undefined &&
                currentValues[item.id] === submittedFields[item.id] &&
                returned !== currentValues[item.id]
              ) {
                nextValues[item.id] = returned;
                valuesChanged = true;
              }
            }
            if (valuesChanged) {
              syncFieldValuesRef.current = nextValues;
              setSyncFieldValues(nextValues);
            }
            endSave(true, gen);
          }
        } catch (err) {
          if (gen === sessionGenRef.current) {
            if (!options?.silent) setError(formatSaveError(err));
            endSave(false, gen);
          }
        } finally {
          if (gen === sessionGenRef.current) {
            syncFieldPendingRef.current[field.id] = false;
          }
        }
      });
    },
    [
      feed,
      syncPluginUnavailable,
      beginSave,
      enqueueWrite,
      updateFeed,
      endSave,
      formatSaveError,
    ],
  );
  const syncFieldCommitRef = useRef(commitSyncField);
  syncFieldCommitRef.current = commitSyncField;

  const flushPendingOnClose = useCallback(() => {
    if (promptTimerRef.current) {
      clearTimeout(promptTimerRef.current);
      promptTimerRef.current = null;
    }
    if (titleDraftRef.current.trim() !== savedRef.current.title) {
      titleCommitRef.current({ silent: true });
    }
    promptCommitRef.current({ silent: true });
    if (!syncFieldUnavailableRef.current) {
      for (const field of syncFieldsRef.current) {
        if (!syncFieldDirtyRef.current[field.id]) continue;
        if (syncFieldPendingRef.current[field.id]) continue;
        const value = syncFieldValuesRef.current[field.id] ?? "";
        const baseline =
          savedRef.current.syncFields[field.id] ?? field.default ?? "";
        if (value === baseline) continue;
        syncFieldCommitRef.current(field, undefined, { silent: true });
      }
    }
  }, []);

  // 卸载时 flush 标题、摘要提示词与同步字段的未保存草稿（静默，避免卸载后 setState）
  useEffect(() => {
    return () => {
      if (promptTimerRef.current) {
        clearTimeout(promptTimerRef.current);
        promptTimerRef.current = null;
      }
      clearSavedFlashTimer();
      titleCommitRef.current({ silent: true });
      promptCommitRef.current({ silent: true });
      if (!syncFieldUnavailableRef.current) {
        for (const field of syncFieldsRef.current) {
          if (!syncFieldDirtyRef.current[field.id]) continue;
          if (syncFieldPendingRef.current[field.id]) continue;
          const value = syncFieldValuesRef.current[field.id] ?? "";
          const baseline =
            savedRef.current.syncFields[field.id] ?? field.default ?? "";
          if (value === baseline) continue;
          syncFieldCommitRef.current(field, undefined, { silent: true });
        }
      }
    };
  }, [clearSavedFlashTimer]);

  const handleTitleChange = (value: string) => {
    setTitle(value);
    titleDraftRef.current = value;
  };

  const handleTitleCommit = () => {
    commitTitle();
  };

  const handlePromptChange = (value: string) => {
    setSummaryPromptReminder(value);
    promptDraftRef.current = value;
    if (promptTimerRef.current) {
      clearTimeout(promptTimerRef.current);
      promptTimerRef.current = null;
    }
    if (Array.from(value).length > SUMMARY_PROMPT_REMINDER_MAX_LENGTH) return;
    promptTimerRef.current = setTimeout(() => {
      promptTimerRef.current = null;
      promptCommitRef.current();
    }, 600);
  };

  const handlePromptBlur = () => {
    commitPrompt();
  };

  const handleFolderChange = (nextFolderId: string) => {
    if (!feed || syncPluginUnavailable) return;
    setError(null);
    setFolderId(nextFolderId);
    const gen = sessionGenRef.current;
    const feedIdAtStart = feed.id;
    const seq = ++folderReqSeqRef.current;
    beginSave();
    void enqueueWrite(async () => {
      try {
        const result = await moveFeed.mutateAsync({
          id: feedIdAtStart,
          folderId: nextFolderId || null,
        });
        if (gen !== sessionGenRef.current) return;
        // 同步源托管订阅的文件夹以远端回显为准；本地订阅返回 undefined 时按目标值兜底
        const confirmedFolderId =
          result && typeof result === "object" && "folderId" in result
            ? (result.folderId ?? "")
            : nextFolderId;
        if (seq === folderReqSeqRef.current) {
          savedRef.current = {
            ...savedRef.current,
            folderId: confirmedFolderId,
          };
          setFolderId(confirmedFolderId);
        }
        endSave(true, gen);
      } catch (err) {
        if (gen !== sessionGenRef.current) return;
        if (seq === folderReqSeqRef.current) {
          setFolderId(savedRef.current.folderId);
        }
        setError(formatSaveError(err));
        endSave(false, gen);
      }
    });
  };

  type AiField =
    | "autoTranslate"
    | "autoSummary"
    | "qualityAutoScore";

  const saveAiField = (
    field: AiField,
    next: boolean | null,
    rollback: () => void,
  ) => {
    if (!feed) return;
    setError(null);
    const gen = sessionGenRef.current;
    const feedIdAtStart = feed.id;
    beginSave();
    const payload =
      field === "autoTranslate"
        ? { id: feedIdAtStart, autoTranslate: next }
        : field === "autoSummary"
          ? { id: feedIdAtStart, autoSummary: next }
          : { id: feedIdAtStart, qualityAutoScore: next };
    void (async () => {
      try {
        // 后端 AI 覆盖是整行写：与标题/文件夹/提示词走同一串行队列，避免读后写覆盖
        await enqueueWrite(() => updateFeedAI.mutateAsync(payload));
        if (gen === sessionGenRef.current) aiSavedRef.current[field] = next;
        endSave(true, gen);
      } catch {
        if (gen !== sessionGenRef.current) return;
        rollback();
        setError(t("feeds.update_failed"));
        endSave(false, gen);
      }
    })();
  };

  const changeAiTriState = (
    field: AiField,
    next: boolean | null,
  ) => {
    const setters = {
      autoTranslate: setAutoTranslate,
      autoSummary: setAutoSummary,
      qualityAutoScore: setQualityAutoScore,
    };
    const setter = setters[field];
    setter(next);
    saveAiField(field, next, () => {
      const confirmed = aiSavedRef.current[field];
      setter((cur) => (cur === next ? confirmed : cur));
    });
  };

  const changeArticleMode = (next: FeedArticleMode | null) => {
    if (!feed) return;
    setError(null);
    setArticleMode(next);
    const gen = sessionGenRef.current;
    const feedIdAtStart = feed.id;
    beginSave();
    void (async () => {
      try {
        await enqueueWrite(() =>
          updateFeedAI.mutateAsync({ id: feedIdAtStart, articleMode: next }),
        );
        if (gen === sessionGenRef.current) aiSavedRef.current.articleMode = next;
        endSave(true, gen);
      } catch {
        if (gen !== sessionGenRef.current) return;
        setArticleMode((cur) =>
          cur === next ? aiSavedRef.current.articleMode : cur,
        );
        setError(t("feeds.update_failed"));
        endSave(false, gen);
      }
    })();
  };

  const handleR18Change = (next: boolean) => {
    if (!feed) return;
    setError(null);
    setR18(next);
    const gen = sessionGenRef.current;
    const feedIdAtStart = feed.id;
    beginSave();
    void (async () => {
      try {
        await enqueueWrite(() =>
          updateFeedAI.mutateAsync({ id: feedIdAtStart, isR18: next }),
        );
        if (gen === sessionGenRef.current) aiSavedRef.current.isR18 = next;
        endSave(true, gen);
      } catch {
        if (gen !== sessionGenRef.current) return;
        const confirmed = aiSavedRef.current.isR18;
        setR18((cur) => (cur === next ? confirmed : cur));
        setError(t("feeds.update_failed"));
        endSave(false, gen);
      }
    })();
  };

  const changeBadgeOverrides = (
    patch: Parameters<typeof patchFeedBadgeOverrides>[1],
  ) => {
    if (!feed) return;
    const next = patchFeedBadgeOverrides(badgeDraftRef.current, patch);
    if (feedBadgeOverridesEqual(badgeDraftRef.current, next)) return;
    setError(null);
    badgeDraftRef.current = next;
    setBadgeOverrides(next);
    const gen = sessionGenRef.current;
    const feedIdAtStart = feed.id;
    beginSave();
    void (async () => {
      try {
        await enqueueWrite(() =>
          updateFeedBadges.mutateAsync({ id: feedIdAtStart, overrides: next }),
        );
        if (gen === sessionGenRef.current) badgeSavedRef.current = next;
        endSave(true, gen);
      } catch {
        if (gen !== sessionGenRef.current) return;
        const confirmed = badgeSavedRef.current;
        badgeDraftRef.current = confirmed;
        setBadgeOverrides(confirmed);
        setError(t("feeds.update_failed"));
        endSave(false, gen);
      }
    })();
  };

  const handleProxyChange = (next: ProxyMode) => {
    if (!feed || proxySaving) return;
    const prev = proxyMode;
    setError(null);
    setProxyMode(next);
    setProxySaving(true);
    const gen = sessionGenRef.current;
    const feedIdAtStart = feed.id;
    beginSave();
    void updateFeedProxy
      .mutateAsync({ id: feedIdAtStart, override: { mode: next } })
      .then((result) => {
        if (gen !== sessionGenRef.current) return;
        setProxyMode(result?.feed?.proxyMode ?? next);
        setEffective(result.effective);
        endSave(true, gen);
      })
      .catch(() => {
        if (gen !== sessionGenRef.current) return;
        setProxyMode(prev);
        setError(t("feeds.update_failed"));
        endSave(false, gen);
      })
      .finally(() => {
        if (gen === sessionGenRef.current) setProxySaving(false);
      });
  };

  const commitUrl = useCallback(async () => {
    if (!feed || urlSubmittingRef.current || syncPluginUnavailable) return;
    const currentFeed = feed;
    const trimmed = urlDraftRef.current.trim();
    if (!isValidFeedUrl(trimmed)) {
      setError(t("feeds.url_invalid"));
      return;
    }
    if (trimmed === savedRef.current.url) {
      urlDraftRef.current = savedRef.current.url;
      setUrl(savedRef.current.url);
      setUrlEditing(false);
      return;
    }
    urlSubmittingRef.current = true;
    setUrlSubmitting(true);
    setError(null);
    const gen = sessionGenRef.current;
    const pluginSource = currentFeed.sourceType === "plugin";
    beginSave();
    let ok = false;
    try {
      // 同步源托管订阅不走本地合并预览：地址随同步源更新，远端拒绝时直接回显后端原文
      if (!pluginSource) {
        let preview: FeedMergePreview | null = null;
        try {
          preview = await getFeedMergePreview(currentFeed.id, trimmed);
        } catch {
          // 探测失败不拦，下面 PATCH 还有 409 兜底
          preview = null;
        }
        if (gen !== sessionGenRef.current) return;
        if (preview?.target) {
          setMergePreview(preview);
          return;
        }
      }

      try {
        await updateFeedUrl(currentFeed.id, trimmed);
      } catch (err) {
        if (!pluginSource && err instanceof ApiError && err.status === 409) {
          try {
            const again = await getFeedMergePreview(currentFeed.id, trimmed);
            if (again?.target) {
              if (gen === sessionGenRef.current) {
                setMergePreview(again);
              }
              return;
            }
          } catch {
            // 二次探测失败，退回通用冲突提示
          }
          if (gen === sessionGenRef.current) {
            setError(t("feeds.url_conflict_hint"));
          }
        } else if (gen === sessionGenRef.current) {
          setError(formatSaveError(err));
        }
        return;
      }

      if (gen !== sessionGenRef.current) return;
      savedRef.current = { ...savedRef.current, url: trimmed };
      urlDraftRef.current = trimmed;
      setUrl(trimmed);
      setUrlEditing(false);
      ok = true;
      // 确认新地址后立刻用新地址刷新一次（force 跳过同主机间隔，旧文章按 feed_id 关联不动）
      // 同步源托管订阅的远端已更新，刷新一次本地订阅即可，不额外走本地 RSS 抓取
      if (!pluginSource) {
        try {
          await refreshFeeds([currentFeed.id], true);
        } catch {
          // 刷新失败不影响地址保存结果
        }
      }
      void queryClient.invalidateQueries({ queryKey: ["feeds"] });
      void queryClient.invalidateQueries({ queryKey: ["entries"] });
      void queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
      void queryClient.invalidateQueries({
        queryKey: ["feed-stats", currentFeed.id],
      });
    } finally {
      if (gen === sessionGenRef.current) {
        urlSubmittingRef.current = false;
        setUrlSubmitting(false);
        endSave(ok, gen);
      }
    }
  }, [
    feed,
    syncPluginUnavailable,
    beginSave,
    endSave,
    queryClient,
    formatSaveError,
    t,
  ]);

  const startUrlEdit = () => {
    if (syncPluginUnavailable) return;
    urlDraftRef.current = savedRef.current.url;
    setUrl(savedRef.current.url);
    setUrlEditing(true);
    setError(null);
  };

  const cancelUrlEdit = () => {
    urlDraftRef.current = savedRef.current.url;
    setUrl(savedRef.current.url);
    setUrlEditing(false);
    setError(null);
  };

  // 确认合并：把当前订阅并进撞车的那个订阅（保留目标，条目/星标一起挪过去）
  const handleConfirmMerge = async () => {
    if (!feed || !mergePreview?.target || mergingRef.current) return;
    mergingRef.current = true;
    setIsMerging(true);
    setError(null);
    try {
      await mergeFeed(feed.id, mergePreview.target.id);
      try {
        await refreshFeeds([mergePreview.target.id], true);
      } catch {
        // 刷新失败不影响合并结果（条目/星标已并入目标订阅）
      }
      void queryClient.invalidateQueries({ queryKey: ["feeds"] });
      void queryClient.invalidateQueries({ queryKey: ["entries"] });
      void queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
      void queryClient.invalidateQueries({ queryKey: ["feed-stats"] });
      setMergePreview(null);
      onOpenChange(false);
    } catch {
      setError(t("feeds.update_failed"));
    } finally {
      mergingRef.current = false;
      setIsMerging(false);
    }
  };

  // 取消合并：回到表单，并把输入框复位回原地址（否则留着被占用的地址易误解）
  const handleCancelMerge = () => {
    setMergePreview(null);
    setError(null);
    urlDraftRef.current = savedRef.current.url;
    setUrl(savedRef.current.url);
    setUrlEditing(false);
  };

  const handleDialogOpenChange = (nextOpen: boolean) => {
    if (!nextOpen) flushPendingOnClose();
    onOpenChange(nextOpen);
  };

  const handleClose = () => {
    flushPendingOnClose();
    onOpenChange(false);
  };

  const errorBanner = error ? (
    <div
      role="alert"
      className="rounded-[10px] border border-destructive/25 bg-destructive/10 px-3 py-2 text-[12.5px] leading-normal text-destructive"
    >
      {error}
    </div>
  ) : null;

  // 顶部统计条（常规分区最上方；其余分区不显示）
  const latestText = stats
    ? stats.latestEntryAt
      ? formatRelativeTime(stats.latestEntryAt, t)
      : t("feeds.edit_stats_no_data")
    : t("feeds.edit_stats_no_data");
  const perDayText = stats
    ? stats.entriesPerDay.toFixed(1)
    : t("feeds.edit_stats_no_data");
  const unreadText = unreadCounts
    ? t("feeds.edit_stats_unread_count", {
        count: unreadCounts.counts[feed?.id ?? ""] ?? 0,
      })
    : t("feeds.edit_stats_no_data");
  const maxWeekly = stats ? Math.max(...stats.weeklyCounts) : 0;
  const weeklyBars = [0, 1, 2, 3].map((index) => {
    const count = stats ? stats.weeklyCounts[index] : null;
    const height =
      stats && maxWeekly > 0 && count
        ? Math.max(2, Math.round((count / maxWeekly) * 22))
        : 2;
    const title = !stats
      ? t("feeds.edit_stats_weekly")
      : index === 3
        ? t("feeds.edit_stats_this_week", { count: count ?? 0 })
        : t("feeds.edit_stats_week_ago", {
            weeks: 4 - index,
            count: count ?? 0,
          });
    return { index, height, title };
  });
  const weeklyAriaLabel = stats
    ? t("feeds.edit_stats_weekly_aria", {
        counts: stats.weeklyCounts.join(" / "),
      })
    : t("feeds.edit_stats_weekly");

  const statsBars = (
    <div
      role="img"
      aria-label={weeklyAriaLabel}
      className="flex h-[22px] items-end gap-[3px]"
    >
      {weeklyBars.map((bar) => (
        <span
          key={bar.index}
          title={bar.title}
          style={{ height: `${bar.height}px` }}
          className={cn(
            "w-[10px] rounded-[2px]",
            !stats
              ? "bg-foreground/25"
              : bar.index === 3
                ? "bg-foreground"
                : "bg-foreground/55",
          )}
        />
      ))}
    </div>
  );

  const statsCell = (
    label: string,
    value: ReactNode,
    options?: { dot?: boolean },
  ) => (
    <div className="min-w-0">
      <div className="flex items-center gap-1.5 text-[11.5px] leading-4 text-muted-foreground">
        <span className="truncate">{label}</span>
      </div>
      <div className="mt-1 flex items-center gap-1.5 text-[14px] font-semibold leading-5 tabular-nums text-foreground">
        {options?.dot && (
          <span
            className="size-1.5 shrink-0 rounded-full bg-success"
            aria-hidden="true"
          />
        )}
        {value}
      </div>
    </div>
  );

  const statsItems = {
    latest: statsCell(t("feeds.edit_stats_latest"), latestText, {
      dot: Boolean(stats?.latestEntryAt),
    }),
    perDay: statsCell(t("feeds.edit_stats_per_day"), perDayText),
    unread: statsCell(t("feeds.edit_stats_unread"), unreadText),
    weekly: statsCell(t("feeds.edit_stats_weekly"), statsBars),
  };

  // 桌面：四列无卡片底、列间 1px 发丝线；移动：2×2 白卡
  const desktopStatsBar = (
    <div
      data-testid="feed-stats-desktop"
      className="grid grid-cols-4 divide-x divide-border/60"
    >
      <div className="min-w-0 pr-3.5">{statsItems.latest}</div>
      <div className="min-w-0 px-3.5">{statsItems.perDay}</div>
      <div className="min-w-0 px-3.5">{statsItems.unread}</div>
      <div className="min-w-0 pl-3.5">{statsItems.weekly}</div>
    </div>
  );

  const mobileStatsCard = (
    <div
      data-testid="feed-stats-mobile"
      className={cn(cardClass, "grid grid-cols-2 gap-x-4 gap-y-3.5 p-3.5")}
    >
      {statsItems.latest}
      {statsItems.perDay}
      {statsItems.unread}
      {statsItems.weekly}
    </div>
  );

  const setSyncFieldValue = (field: SyncFeedField, next: string) => {
    syncFieldDirtyRef.current[field.id] = true;
    const nextValues = { ...syncFieldValuesRef.current, [field.id]: next };
    syncFieldValuesRef.current = nextValues;
    setSyncFieldValues(nextValues);
  };

  // 同步源额外字段控件：与文件夹批量设置共用同一套控件，宿主只透传原始文本。
  const renderSyncFieldControl = (field: SyncFeedField) => {
    const value =
      syncFieldValues[field.id] ??
      feed?.syncFields?.[field.id] ??
      field.default ??
      "";
    return (
      <SyncFeedFieldControl
        field={field}
        value={value}
        inputId={`sync-field-${field.id}`}
        disabled={syncPluginUnavailable}
        onChange={(next) => setSyncFieldValue(field, next)}
        onBlur={() => {
          if (!syncPluginUnavailable) commitSyncField(field);
        }}
        onSelectChange={(next) => {
          if (syncPluginUnavailable) return;
          setSyncFieldValue(field, next);
          commitSyncField(field, next);
        }}
      />
    );
  };

  // 常规分区
  const generalPane = (
    <div className="flex flex-col gap-3 md:gap-3.5">
      {isMobile ? mobileStatsCard : desktopStatsBar}
      {syncPluginUnavailable && (
        <div
          data-slot="sync-plugin-paused"
          className="rounded-[10px] border border-border bg-secondary/40 px-3 py-2 text-xs leading-relaxed text-muted-foreground"
        >
          {t("feeds.sync_plugin_paused_edit_hint", {
            plugin: syncPluginLabel,
          })}
        </div>
      )}
      <section className={cn(cardClass, "p-3.5 md:p-4")}>
        <div className="grid grid-cols-1 gap-3.5 md:grid-cols-2">
          <div className="flex flex-col gap-1.5">
            <label htmlFor="feed-title-input" className={fieldLabelClass}>
              {t("feeds.feed_title")}
            </label>
            <input
              id="feed-title-input"
              type="text"
              value={title}
              onChange={(e) => handleTitleChange(e.target.value)}
              onBlur={handleTitleCommit}
              onKeyDown={(e) => {
                if (e.key === "Enter") {
                  e.preventDefault();
                  (e.currentTarget as HTMLInputElement).blur();
                  handleTitleCommit();
                }
              }}
              readOnly={syncPluginUnavailable}
              aria-disabled={syncPluginUnavailable || undefined}
              placeholder={feed?.title}
              className={cn(
                fieldClass,
                syncPluginUnavailable &&
                  "cursor-not-allowed bg-secondary/50 text-muted-foreground focus:border-border focus:ring-0",
              )}
              autoFocus={!syncPluginUnavailable}
            />
            {/* 52-3：清空名称 = 存成默认名称（后端重抓取该源的 feed 标题） */}
            {isResetToDefault && (
              <p className={hintClass}>{t("feeds.title_reset_hint")}</p>
            )}
          </div>
          <div className="flex flex-col gap-1.5">
            <span className={fieldLabelClass}>
              {t("feeds.edit_folder_label")}
            </span>
            <FeedFolderTreeSelect
              ariaLabel={t("feeds.edit_folder_label")}
              value={folderId}
              onChange={handleFolderChange}
              options={folderOptions}
              disabled={syncPluginUnavailable}
            />
          </div>
        </div>
        <div className="mt-3.5 flex flex-col gap-1.5">
          <label htmlFor="feed-url-input" className={fieldLabelClass}>
            {t("feeds.feed_url")}
          </label>
          {/* 52-3：URL 可复制；点「修改」后才可编辑（长地址用单行输入框，聚焦后左右滚动查看） */}
          <div
            className={cn(
              "flex h-10 items-stretch overflow-hidden rounded-[10px] border border-border bg-card",
              "transition-[border-color,box-shadow] focus-within:border-foreground/25 focus-within:ring-[3px] focus-within:ring-foreground/10",
            )}
          >
            <input
              id="feed-url-input"
              type="text"
              value={url}
              onChange={(e) => {
                setUrl(e.target.value);
                urlDraftRef.current = e.target.value;
              }}
              onBlur={() => {
                if (urlEditing && !urlSubmittingRef.current) void commitUrl();
              }}
              onKeyDown={(e) => {
                if (e.key === "Enter") {
                  e.preventDefault();
                  void commitUrl();
                }
              }}
              readOnly={!urlEditing || syncPluginUnavailable}
              aria-disabled={syncPluginUnavailable || undefined}
              title={url}
              placeholder={feed?.url}
              spellCheck={false}
              autoComplete="off"
              autoCapitalize="off"
              autoCorrect="off"
              className={cn(
                "min-w-0 flex-1 border-0 bg-transparent px-3 text-[13.5px] whitespace-nowrap outline-none",
                "placeholder:text-muted-foreground/60",
                urlEditing && !syncPluginUnavailable
                  ? "text-foreground"
                  : "cursor-default text-foreground/80",
                syncPluginUnavailable && "cursor-not-allowed text-muted-foreground",
              )}
            />
            {url.trim() && (
              <button
                type="button"
                onMouseDown={(e) => {
                  if (urlEditing) e.preventDefault();
                }}
                onClick={() =>
                  void copyToClipboard(
                    url.trim(),
                    t("actions.copied_feed_url"),
                    t("actions.copy_failed"),
                  )
                }
                title={t("actions.copy_feed_url")}
                aria-label={t("actions.copy_feed_url")}
                className={cn(
                  "flex shrink-0 items-center gap-1.5 border-l border-border/60 px-3 text-[13px] font-medium text-foreground/80",
                  "transition-colors hover:bg-secondary/60 max-md:w-[38px] max-md:justify-center max-md:px-0",
                )}
              >
                <Copy className="size-4" aria-hidden="true" />
                {!isMobile && <span>{t("actions.copy")}</span>}
              </button>
            )}
            {/* 「修改」切换地址可编辑；编辑态显示确认 / 取消（取消用 onMouseDown preventDefault 防失焦误提交） */}
            {urlEditing ? (
              <>
                <button
                  type="button"
                  onMouseDown={(e) => e.preventDefault()}
                  onClick={() => void commitUrl()}
                  disabled={urlSubmitting || syncPluginUnavailable}
                  title={t("feeds.url_edit_confirm")}
                  aria-label={t("feeds.url_edit_confirm")}
                  className={cn(
                    "flex w-10 shrink-0 items-center justify-center border-l border-border/60 text-muted-foreground",
                    "transition-colors hover:bg-secondary/60 hover:text-foreground disabled:cursor-not-allowed disabled:opacity-50 max-md:w-[38px]",
                  )}
                >
                  <Check className="size-4" aria-hidden="true" />
                </button>
                <button
                  type="button"
                  onMouseDown={(e) => e.preventDefault()}
                  onClick={cancelUrlEdit}
                  title={t("feeds.url_edit_cancel")}
                  aria-label={t("feeds.url_edit_cancel")}
                  className={cn(
                    "flex w-10 shrink-0 items-center justify-center border-l border-border/60 text-muted-foreground",
                    "transition-colors hover:bg-secondary/60 hover:text-foreground max-md:w-[38px]",
                  )}
                >
                  <X className="size-4" aria-hidden="true" />
                </button>
              </>
            ) : (
              <button
                type="button"
                disabled={syncPluginUnavailable}
                onClick={startUrlEdit}
                title={
                  syncPluginUnavailable
                    ? t("feeds.sync_plugin_fields_locked")
                    : t("feeds.url_edit")
                }
                aria-label={
                  syncPluginUnavailable
                    ? t("feeds.sync_plugin_fields_locked")
                    : t("feeds.url_edit")
                }
                className={cn(
                  "flex w-10 shrink-0 items-center justify-center border-l border-border/60 text-muted-foreground",
                  "transition-colors hover:bg-secondary/60 hover:text-foreground max-md:w-[38px]",
                  "disabled:cursor-not-allowed disabled:opacity-50 disabled:hover:bg-transparent",
                )}
              >
                <Pencil className="size-4" aria-hidden="true" />
              </button>
            )}
          </div>
          {urlEditing && !syncPluginUnavailable && (
            <p className={hintClass}>{t("feeds.url_change_hint")}</p>
          )}
        </div>
      </section>
      {/* 16-14：MCP 订阅的取数配置入口（连接/工具 + 编辑按钮，进向导编辑模式） */}
      {isMCPFeed && (
        <section className={cn(cardClass, "px-3.5 py-3 md:px-4")}>
          <div className="flex items-center justify-between gap-3">
            <div className="min-w-0">
              <div className={rowLabelClass}>{t("feeds.mcp_config_title")}</div>
              {feed?.mcpConfig && (
                <div className="mt-1 truncate text-xs text-muted-foreground">
                  {t("feeds.mcp_config_summary", {
                    target:
                      feed.mcpConfig.kind === "tool"
                        ? (feed.mcpConfig.toolName ?? "")
                        : (feed.mcpConfig.resourceUri ?? ""),
                  })}
                </div>
              )}
            </div>
            <button
              type="button"
              onClick={() => setMcpWizardOpen(true)}
              className={cn(
                "h-[30px] shrink-0 rounded-lg border border-border bg-card px-3 text-[12.5px] font-medium text-foreground",
                "transition-colors hover:bg-secondary/60",
              )}
            >
              {t("feeds.mcp_config_edit")}
            </button>
          </div>
        </section>
      )}
    </div>
  );

  // 规则分区（直接规则启停/编辑 + 继承规则只读折叠；规则即时生效，不走右下角保存）
  const rulesPane = (
    <div className="flex flex-col gap-3 md:gap-3.5">
      <section className={cn(cardClass, "px-3.5 py-2.5 md:px-4 md:py-3")}>
        <div className="flex items-center justify-between gap-3">
          <h3 className="text-xs font-semibold tracking-[0.03em] text-muted-foreground">
            {t("feeds.edit_rules_title")}
          </h3>
          <Button
            size="sm"
            variant="ghost"
            onPress={handleNewRule}
            className="h-7 shrink-0 gap-1 rounded-lg px-2 text-xs font-medium"
          >
            <Plus className="size-3.5" aria-hidden="true" />
            {t("feeds.edit_rules_new")}
          </Button>
        </div>
        {rulesLoading ? (
          <div className="py-3 text-center text-xs text-muted-foreground">
            …
          </div>
        ) : directRules.length === 0 ? (
          <div className="py-3 text-center text-xs text-muted-foreground">
            <div>{t("automation.empty")}</div>
            <div className="mt-1">{t("feeds.edit_rules_empty")}</div>
          </div>
        ) : (
          <ul className="mt-1 divide-y divide-border/50">
            {directRules.map((rule) => (
              <li
                key={rule.id}
                className={cn(
                  "flex items-start gap-2.5 py-2.5",
                  !rule.enabled && "opacity-60",
                )}
              >
                <div className="pt-0.5">
                  <HeroSwitch
                    isSelected={rule.enabled}
                    isDisabled={updateFilter.isPending}
                    onChange={(next) => void handleToggleRule(rule, next)}
                    aria-label={t("feeds.edit_rules_toggle_aria", {
                      name: rule.name,
                    })}
                  />
                </div>
                <button
                  type="button"
                  onClick={() => openEditRule(rule)}
                  className="min-w-0 flex-1 text-left"
                >
                  <span className="block truncate text-sm font-medium text-foreground hover:underline">
                    {rule.name}
                  </span>
                  <span className="mt-1 flex min-w-0 items-center gap-1.5 text-xs text-muted-foreground">
                    <span className="max-w-full truncate font-mono">
                      {describeConditions(rule.conditions ?? [], t)}
                    </span>
                    <span className="shrink-0 text-border">→</span>
                    <span className="min-w-0 truncate">
                      {describeActions(rule.actions ?? {}, t)}
                    </span>
                  </span>
                  <span className="mt-1 flex min-w-0 flex-wrap items-center gap-x-2 text-[11px] text-muted-foreground">
                    {!rule.enabled && (
                      <span className="shrink-0 text-[11px] font-medium">
                        {t("feeds.edit_rules_disabled")}
                      </span>
                    )}
                    <span>
                      {rule.lastMatchedAt
                        ? t("automation.last_matched", {
                            time: formatRelativeTime(rule.lastMatchedAt, t),
                          })
                        : t("automation.never_matched")}
                    </span>
                  </span>
                </button>
                <div className="flex shrink-0 items-center gap-1">
                  <span className="text-[11px] tabular-nums text-muted-foreground">
                    {t("automation.hits", { count: rule.matchCount })}
                  </span>
                  <button
                    type="button"
                    onClick={() => openEditRule(rule)}
                    aria-label={t("automation.edit")}
                    title={t("automation.edit")}
                    className="flex size-7 items-center justify-center rounded-md text-muted-foreground transition-colors hover:bg-secondary hover:text-foreground"
                  >
                    <Pencil className="size-3.5" aria-hidden="true" />
                  </button>
                </div>
              </li>
            ))}
          </ul>
        )}
      </section>
      {inheritedRules.length > 0 && (
        <section className={cardClass}>
          <button
            type="button"
            aria-expanded={inheritedRulesOpen}
            onClick={() => setInheritedRulesOpen((value) => !value)}
            className="flex w-full items-center justify-between gap-2 px-3.5 py-2.5 text-left md:px-4"
          >
            <span className="flex min-w-0 items-center gap-2">
              <span className="truncate text-xs font-semibold tracking-[0.03em] text-muted-foreground">
                {t("feeds.edit_rules_inherited")}
              </span>
              <span className="shrink-0 rounded-[4px] border border-border/60 bg-secondary/40 px-1.5 py-px text-[11px] font-medium leading-4 tabular-nums text-muted-foreground">
                {inheritedRules.length}
              </span>
            </span>
            {inheritedRulesOpen ? (
              <ChevronUp
                className="size-4 shrink-0 text-muted-foreground"
                aria-hidden="true"
              />
            ) : (
              <ChevronDown
                className="size-4 shrink-0 text-muted-foreground"
                aria-hidden="true"
              />
            )}
          </button>
          {inheritedRulesOpen && (
            <ul className="divide-y divide-border/50 border-t border-border/50">
              {inheritedRules.map(({ rule, folderId: scopeFolderId }) => (
                <li
                  key={rule.id}
                  className="flex items-start gap-2 px-3.5 py-2.5 md:px-4"
                >
                  <button
                    type="button"
                    onClick={() => openEditRule(rule)}
                    className="min-w-0 flex-1 text-left"
                  >
                    <span className="flex min-w-0 flex-wrap items-center gap-x-2 gap-y-1">
                      <span className="shrink-0 rounded-[4px] border border-border/60 bg-secondary/40 px-1.5 py-px text-[11px] font-medium leading-4 text-muted-foreground">
                        {rule.scopeType === "all"
                          ? t("feeds.edit_rules_scope_all")
                          : t("feeds.edit_rules_scope_folder", {
                              name:
                                folderById.get(scopeFolderId ?? "")?.name ??
                                scopeFolderId ??
                                "",
                            })}
                      </span>
                      <span className="min-w-0 truncate text-sm font-medium text-foreground hover:underline">
                        {rule.name}
                      </span>
                    </span>
                    <span className="mt-1 flex min-w-0 items-center gap-1.5 text-xs text-muted-foreground">
                      <span className="max-w-full truncate font-mono">
                        {describeConditions(rule.conditions ?? [], t)}
                      </span>
                      <span className="shrink-0 text-border">→</span>
                      <span className="min-w-0 truncate">
                        {describeActions(rule.actions ?? {}, t)}
                      </span>
                    </span>
                  </button>
                  <button
                    type="button"
                    onClick={() => openEditRule(rule)}
                    aria-label={t("automation.edit")}
                    title={t("automation.edit")}
                    className="flex size-7 shrink-0 items-center justify-center rounded-md text-muted-foreground transition-colors hover:bg-secondary hover:text-foreground"
                  >
                    <Pencil className="size-3.5" aria-hidden="true" />
                  </button>
                </li>
              ))}
            </ul>
          )}
        </section>
      )}
      <p className="px-0.5 text-[11.5px] leading-relaxed text-muted-foreground">
        {t("feeds.edit_rules_live_hint")}
      </p>
    </div>
  );

  // AI 分区
  const aiPane = (
    <div className="flex flex-col gap-3 md:gap-3.5">
      <section className={cn(cardClass, "px-3.5 pb-1.5 pt-2 md:px-4")}>
        <div className="pb-2 pt-0.5 text-xs font-semibold tracking-[0.03em] text-muted-foreground">
          {t("feeds.overrides_group")}
        </div>
        <div className="divide-y divide-border/50">
          <div className={rowClass}>
            <span className={rowLabelClass}>{t("feeds.auto_translate")}</span>
            <TriStateControl
              value={autoTranslate}
              onChange={(v) =>
                changeAiTriState("autoTranslate", v === "smart" ? null : v)
              }
            />
          </div>
          <div className={rowClass}>
            <span className={rowLabelClass}>{t("feeds.auto_summary")}</span>
            <TriStateControl
              value={autoSummary}
              onChange={(v) =>
                changeAiTriState("autoSummary", v === "smart" ? null : v)
              }
            />
          </div>
          {/* 自动质量打分：跟随全局类型范围 / 开 / 关 */}
          <div className={rowClass}>
            <span className={rowLabelClass}>{t("feeds.quality_auto_score")}</span>
            <TriStateControl
              value={qualityAutoScore}
              onChange={(v) =>
                changeAiTriState("qualityAutoScore", v === "smart" ? null : v)
              }
            />
          </div>
        </div>
      </section>
      <section className={cn(cardClass, "p-3.5 md:p-4")}>
        <div className="flex items-center justify-between gap-3 pb-2">
          <label
            htmlFor="feed-summary-prompt-reminder"
            className="text-xs font-semibold tracking-[0.03em] text-muted-foreground"
          >
            {t("feeds.summary_prompt_reminder")}
          </label>
          <span
            className={cn(
              "text-xs tabular-nums",
              reminderTooLong ? "text-destructive" : "text-muted-foreground",
            )}
          >
            {t("feeds.summary_prompt_reminder_count", {
              count: reminderLength,
              max: SUMMARY_PROMPT_REMINDER_MAX_LENGTH,
            })}
          </span>
        </div>
        <textarea
          id="feed-summary-prompt-reminder"
          value={summaryPromptReminder}
          onChange={(e) => handlePromptChange(e.target.value)}
          onBlur={handlePromptBlur}
          rows={6}
          className={cn(
            fieldClass,
            "h-auto min-h-[126px] resize-y py-2.5 leading-[1.65]",
          )}
        />
        {reminderTooLong && (
          <p className="mt-1.5 text-xs text-destructive">
            {t("feeds.summary_prompt_reminder_too_long", {
              max: SUMMARY_PROMPT_REMINDER_MAX_LENGTH,
            })}
          </p>
        )}
      </section>
    </div>
  );

  // 阅读分区
  const readingPane = (
    <div className="flex flex-col gap-3 md:gap-3.5">
      <section className={cn(cardClass, "divide-y divide-border/50 px-3.5 py-1 md:px-4")}>
        {/* 正文打开方式：显示RSS原文 / 跟随全局 / 阅读模式（站内提取全文）/ 原文网站（内嵌加载原站） */}
        <div className={rowClass}>
          <div className="flex items-center gap-0.5">
            <span className={rowLabelClass}>{t("feeds.reader_mode")}</span>
            <InfoHint text={t("feeds.reader_mode_hint")} />
          </div>
          <PillChoiceGroup<"global" | FeedArticleMode>
            value={articleMode ?? "global"}
            onChange={(v) => changeArticleMode(v === "global" ? null : v)}
            ariaLabel={t("feeds.reader_mode")}
            options={[
              { value: "rss", label: t("feeds.reader_mode_off") },
              { value: "global", label: t("feeds.follow_global") },
              { value: "reader", label: t("feeds.reader_mode_on") },
              { value: "site", label: t("feeds.reader_mode_site") },
            ]}
          />
        </div>
        {/* R18 内容：开启后该订阅的条目在列表/预览里整卡模糊，点开详情才清晰 */}
        <div className={rowClass}>
          <div className="min-w-0">
            <div className={rowLabelClass}>{t("feeds.r18_content")}</div>
            <div className="mt-0.5 max-w-[360px] text-xs leading-relaxed text-muted-foreground max-md:max-w-none">
              {t("feeds.r18_content_description")}
            </div>
          </div>
          <HeroSwitch
            isSelected={r18}
            onChange={handleR18Change}
            aria-label={t("feeds.r18_content")}
          />
        </div>
      </section>
      <section
        className={cn(cardClass, "divide-y divide-border/50 px-3.5 py-1 md:px-4")}
        data-testid="feed-badge-overrides"
      >
        <div className={rowClass}>
          <div className="flex items-center gap-0.5">
            <span className={rowLabelClass}>
              {t("feeds.feed_badge_override_title")}
            </span>
            <InfoHint text={t("feeds.feed_badge_override_hint")} />
          </div>
          <TriStateControl
            value={badgeOverrides?.enabled ?? null}
            onChange={(value) =>
              changeBadgeOverrides({
                enabled: typeof value === "boolean" ? value : null,
              })
            }
            inheritLabel={t("feeds.follow_global")}
            onLabel={t("feeds.on")}
            offLabel={t("feeds.off")}
          />
        </div>
        <div className={rowClass}>
          <span className={rowLabelClass}>
            {t("feeds.feed_badge_scope_label")}
          </span>
          <PillChoiceGroup<"global" | FeedIconBadgeScope>
            ariaLabel={t("feeds.feed_badge_scope_label")}
            value={badgeOverrides?.scope ?? "global"}
            onChange={(value) =>
              changeBadgeOverrides({
                scope: value === "global" ? null : value,
              })
            }
            options={[
              { value: "global", label: t("feeds.follow_global") },
              { value: "sidebar", label: t("feeds.feed_badge_scope_sidebar") },
              { value: "entries", label: t("feeds.feed_badge_scope_entries") },
              { value: "both", label: t("feeds.feed_badge_scope_both") },
            ]}
          />
        </div>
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
                <PillChoiceGroup<"global" | FeedIconBadgeVisibility>
                  ariaLabel={entry.label}
                  value={badgeOverrides?.visibility?.[entry.key] ?? "global"}
                  onChange={(value) =>
                    changeBadgeOverrides({
                      visibility: {
                        [entry.key]: value === "global" ? null : value,
                      },
                    })
                  }
                  options={[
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
    </div>
  );

  // 网络分区
  const networkPane = (
    <div className="flex flex-col gap-3 md:gap-3.5">
      <section className={cn(cardClass, "px-3.5 pb-3 pt-1 md:px-4")}>
        {/* 代理（14 批）：跟随上级（文件夹链 → 全局）/ 走代理 / 直连 */}
        <div className={rowClass}>
          <span className={rowLabelClass}>{t("proxy.override_label")}</span>
          <TriStateControl
            value={proxyMode === "inherit" ? null : proxyMode === "proxy"}
            onChange={(next) =>
              handleProxyChange(
                next === null ? "inherit" : next ? "proxy" : "direct",
              )
            }
            disabled={proxySaving}
            inheritLabel={t("proxy.follow_parent")}
            onLabel={t("proxy.use_proxy")}
            offLabel={t("proxy.direct")}
          />
        </div>
        {/* 下面直接显示这一条实际会怎么走 */}
        {shownEffective && (
          <div className="flex justify-end border-t border-border/50 pt-2.5">
            <ProxyEffectiveLine effective={shownEffective} />
          </div>
        )}
      </section>
    </div>
  );

  // 来自插件分区：按插件分组的可折叠卡片；统一 area 与旧轨沙箱页合并到同一组
  const pluginsPane = (
    <div className="flex flex-col gap-3 md:gap-3.5" data-testid="feed-plugins-pane">
      {pluginGroups.length === 0 ? (
        <section
          className={cn(
            cardClass,
            "flex flex-col items-center gap-2 border-dashed bg-card/50 px-4 py-8 text-center",
          )}
          data-testid="feed-plugins-empty"
        >
          <div className="flex size-10 items-center justify-center rounded-[11px] border border-border/60 bg-secondary/40 text-muted-foreground">
            <Puzzle className="size-[18px]" aria-hidden="true" />
          </div>
          <div className="text-[13.5px] font-semibold text-foreground">
            {t("feeds.edit_plugins_empty_title")}
          </div>
          <p className="max-w-[300px] text-xs leading-relaxed text-muted-foreground">
            {t("feeds.edit_plugins_empty_desc")}
          </p>
        </section>
      ) : (
        pluginGroups.map((group, groupIndex) => {
          const meta = pluginMetas[group.pluginId];
          const fallbackName =
            group.pluginId === syncPluginId && syncPluginLabel
              ? syncPluginLabel
              : group.pluginId;
          const pluginName = meta?.name || fallbackName;
          const isSyncGroup =
            group.pluginId === syncPluginId &&
            group.entries.some((entry) => entry.kind === "sync");
          const iconName = meta?.icon;
          const hasIcon = Boolean(iconName && isPluginIconName(iconName));
          const collapsed = Boolean(collapsedPluginGroups[group.pluginId]);
          // 分组索引参与 id，避免不同 pluginId 清洗后撞名导致 aria-controls 指向错误面板
          const panelId = `feed-plugin-group-${groupIndex}-${group.pluginId.replace(/[^a-zA-Z0-9_-]/g, "-")}`;
          return (
            <section
              key={group.pluginId}
              className={cn(cardClass, "overflow-hidden")}
              data-plugin-id={group.pluginId}
            >
              <button
                type="button"
                aria-expanded={!collapsed}
                aria-controls={panelId}
                onClick={() =>
                  setCollapsedPluginGroups((prev) => ({
                    ...prev,
                    [group.pluginId]: !prev[group.pluginId],
                  }))
                }
                className="flex w-full items-center justify-between gap-2 px-3.5 py-3 text-left transition-colors hover:bg-secondary/40 md:px-4"
              >
                <span className="flex min-w-0 items-center gap-2">
                  <span className="flex size-7 shrink-0 items-center justify-center rounded-[8px] border border-border/60 bg-secondary/50 text-muted-foreground">
                    {hasIcon ? (
                      <PluginIcon
                        name={iconName}
                        className="size-4"
                        strokeWidth={1.75}
                      />
                    ) : (
                      <Puzzle className="size-4" aria-hidden="true" />
                    )}
                  </span>
                  <span className="min-w-0 truncate text-[13px] font-semibold text-foreground">
                    {pluginName}
                  </span>
                  <span className="shrink-0 rounded-full bg-secondary/70 px-1.5 py-0.5 text-[10.5px] font-medium text-muted-foreground">
                    {t("feeds.edit_plugins_count", {
                      count: group.entries.length,
                    })}
                  </span>
                </span>
                <ChevronDown
                  className={cn(
                    "size-4 shrink-0 text-muted-foreground transition-transform",
                    collapsed && "-rotate-90",
                  )}
                  aria-hidden="true"
                />
              </button>
              {!collapsed && (
                <div
                  id={panelId}
                  className="flex flex-col divide-y divide-border/50 border-t border-border/50"
                >
                  {syncPluginUnavailable && isSyncGroup && (
                    <div
                      data-slot="sync-plugin-paused"
                      className="px-3.5 py-2.5 text-xs leading-relaxed text-muted-foreground md:px-4"
                    >
                      {t("feeds.sync_plugin_paused_edit_hint", {
                        plugin: syncPluginLabel,
                      })}
                    </div>
                  )}
                  {group.entries.map((entry) => {
                    if (entry.kind === "sync") {
                      return (
                        <div
                          key="sync-fields"
                          data-testid="sync-fields-card"
                          className="flex flex-col gap-3.5 px-3.5 py-3 md:px-4"
                        >
                          <div className="text-xs font-semibold tracking-[0.03em] text-muted-foreground">
                            {t("feeds.sync_fields_title")}
                          </div>
                          {syncFields.map((field) => (
                            <div key={field.id} className="flex flex-col gap-1.5">
                              <label
                                htmlFor={`sync-field-${field.id}`}
                                className={fieldLabelClass}
                              >
                                {field.label}
                                {field.required && (
                                  <span className="text-destructive"> *</span>
                                )}
                              </label>
                              {renderSyncFieldControl(field)}
                              {field.help && (
                                <p className={hintClass}>{field.help}</p>
                              )}
                            </div>
                          ))}
                        </div>
                      );
                    }
                    if (entry.kind === "area") {
                      const contribution = entry.contribution;
                      // AreaEntry 自身会按 contribution.variant==="entry" 渲染入口形态；
                      // 宿主 variant 只做白名单映射：block 原样，其余（含 entry）统一 settings
                      const rawVariant = (
                        contribution as { variant?: string }
                      ).variant;
                      return (
                        <div
                          key={`area-${contribution.id}`}
                          className="px-3.5 py-3 md:px-4"
                          data-testid={`feed-plugin-area-${contribution.id}`}
                        >
                          <AreaEntry
                            contribution={contribution}
                            selection={{ feedIds: [String(feed?.id ?? "")] }}
                            variant={rawVariant === "block" ? "block" : "settings"}
                          />
                        </div>
                      );
                    }
                    const contribution = entry.contribution;
                    const sandboxTitle =
                      contribution.label ||
                      t("feeds.edit_plugins_custom_title", {
                        name: pluginName,
                      });
                    return (
                      <div
                        key={`surface-${contribution.id}`}
                        className="px-3.5 py-3 md:px-4"
                        data-testid={`feed-plugin-surface-${contribution.id}`}
                      >
                        <div
                          role="region"
                          aria-label={sandboxTitle}
                          className="overflow-hidden rounded-[10px] border border-border/60 bg-card"
                        >
                          <div className="flex items-center justify-between gap-2 border-b border-border/50 px-3 py-2">
                            <span className="min-w-0 truncate text-xs font-semibold text-foreground">
                              {sandboxTitle}
                            </span>
                          </div>
                          <div className="h-[260px] w-full overflow-y-auto max-md:h-[240px]">
                            <SandboxFrame
                              key={`${group.pluginId}/${contribution.id}/${feed?.id ?? ""}`}
                              pluginId={group.pluginId}
                              page={contribution.page}
                              title={sandboxTitle}
                              permissions={contribution.permissions}
                              feed={{
                                id: String(feed?.id ?? ""),
                                title: savedRef.current.title || feed?.title,
                                url: savedRef.current.url || feed?.url,
                                type: feed?.type,
                              }}
                              locale={i18n.language}
                              className="h-full w-full"
                            />
                          </div>
                        </div>
                      </div>
                    );
                  })}
                </div>
              )}
            </section>
          );
        })
      )}
    </div>
  );

  // 撞车确认卡（不再嵌一层弹窗）
  const conflictPane = mergePreview?.target ? (
    <div className={cn(cardClass, "p-[18px]")}>
      <h3 className="text-[15px] font-semibold text-foreground">
        {t("feeds.url_conflict_title")}
      </h3>
      <p className="mt-2 text-[13px] leading-[1.65] text-muted-foreground">
        {t("feeds.url_conflict_body", {
          target: mergePreview.target.title,
          targetCount: mergePreview.target.entries,
          source: mergePreview.source.title,
          sourceCount: mergePreview.source.entries,
        })}
      </p>
      <div className="mt-4 flex justify-end gap-2 max-md:mt-5">
        <button
          type="button"
          onClick={handleCancelMerge}
          className="h-9 rounded-[9px] border border-border bg-card px-4 text-[13.5px] font-medium text-foreground transition-colors hover:bg-secondary/60 max-md:h-[42px] max-md:flex-1"
        >
          {t("actions.cancel")}
        </button>
        <button
          type="button"
          onClick={handleConfirmMerge}
          disabled={isMerging}
          className="h-9 rounded-[9px] bg-primary px-4 text-[13.5px] font-semibold text-primary-foreground transition-colors hover:bg-primary/90 disabled:cursor-not-allowed disabled:opacity-50 max-md:h-[42px] max-md:flex-1"
        >
          {isMerging ? t("settings.saving") : t("feeds.url_merge_confirm")}
        </button>
      </div>
    </div>
  ) : null;

  const paneContent: ReactNode = isConflict
    ? conflictPane
    : section === "general"
      ? generalPane
      : section === "rules"
        ? rulesPane
        : section === "ai"
          ? aiPane
          : section === "reading"
            ? readingPane
            : section === "plugins"
              ? pluginsPane
              : networkPane;

  const sectionLabel = t(SECTION_LABEL_KEYS[section]);
  const saveStatusText =
    saveFeedback === "saving"
      ? t("feeds.edit_save_state_saving")
      : saveFeedback === "saved"
        ? t("feeds.edit_save_state_saved")
        : "";

  const closeButton = (className?: string) => (
    <button
      type="button"
      onClick={handleClose}
      aria-label={t("entry.close")}
      title={t("entry.close")}
      className={cn(
        "flex shrink-0 items-center justify-center text-muted-foreground transition-colors hover:bg-item-hover hover:text-foreground",
        className,
      )}
    >
      <X className="size-[17px]" aria-hidden="true" />
    </button>
  );

  const identityBlock = (
    <div className="flex min-w-0 items-center gap-2.5">
      <div className="flex size-[38px] shrink-0 items-center justify-center rounded-[11px] border border-border/60 bg-card text-muted-foreground shadow-nf-sm">
        <FeedAvatar iconPath={feed?.iconPath} size={20} />
      </div>
      <div className="min-w-0 flex-1">
        <div className="truncate text-[17px] font-semibold leading-[1.28] tracking-[-0.01em] text-foreground">
          {displayTitle}
        </div>
        {domain && (
          <div className="mt-0.5 truncate text-[11.5px] leading-[1.3] text-muted-foreground">
            {domain}
          </div>
        )}
      </div>
    </div>
  );

  const railIdentityBlock = (
    <div className="flex flex-col gap-2.5 px-2 pb-4">
      <div className="flex size-[38px] items-center justify-center rounded-[11px] border border-border/60 bg-card text-muted-foreground shadow-nf-sm">
        <FeedAvatar iconPath={feed?.iconPath} size={20} />
      </div>
      <div className="min-w-0">
        <div className="line-clamp-2 break-words text-[17px] font-semibold leading-[1.28] tracking-[-0.01em] text-foreground">
          {displayTitle}
        </div>
        {domain && (
          <div className="mt-[3px] truncate text-[11.5px] leading-[1.3] text-muted-foreground">
            {domain}
          </div>
        )}
      </div>
    </div>
  );

  const mobileContent = (
    <div className="flex h-full min-h-0 w-full flex-1 flex-col bg-background safe-area-inset">
      <div className="flex shrink-0 items-center gap-2 pb-1.5 pl-4 pr-3 pt-3.5">
        <DialogTitle className="shrink-0 text-xs font-medium tracking-[0.02em] text-muted-foreground">
          {t("feeds.edit_feed")}
        </DialogTitle>
        <span
          aria-live="polite"
          className="min-w-0 flex-1 truncate text-[11px] text-muted-foreground"
        >
          {saveStatusText}
        </span>
        {closeButton("size-8 rounded-lg")}
      </div>
      <div className="shrink-0 px-4 pb-3.5 pt-0.5">{identityBlock}</div>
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
              disabled={isConflict}
              onClick={() => setSection(id)}
              className={cn(
                "flex min-h-8 min-w-0 flex-1 items-center justify-center gap-0.5 whitespace-normal break-words rounded-lg px-0.5 py-1 text-center text-[11.5px] leading-[1.15] transition-colors",
                "disabled:cursor-not-allowed disabled:opacity-60",
                active
                  ? "bg-card font-semibold text-foreground shadow-nf-sm ring-1 ring-border/40"
                  : "text-muted-foreground",
              )}
            >
              <span className="min-w-0">
                {t(SECTION_LABEL_KEYS[id])}
              </span>
              {id === "rules" && directRules.length > 0 && (
                <span className="shrink-0 rounded-[4px] bg-secondary/80 px-1 text-[10px] font-medium leading-[14px] tabular-nums text-muted-foreground">
                  {directRules.length}
                </span>
              )}
            </button>
          );
        })}
      </nav>
      <div
        data-testid="edit-feed-scroll"
        className="flex min-h-0 flex-1 flex-col gap-3 overflow-y-auto px-3.5 pb-[22px]"
      >
        {errorBanner}
        {paneContent}
      </div>
    </div>
  );

  const desktopContent = (
    <div className="flex h-full min-h-0 w-full flex-1">
      <aside className="flex w-[200px] shrink-0 flex-col border-r border-border/60 bg-secondary/40 px-2.5 pb-3 pt-3.5">
        <DialogTitle className="px-2 pb-3 pt-1 text-[12.5px] font-medium tracking-[0.02em] text-muted-foreground">
          {t("feeds.edit_feed")}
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
                disabled={isConflict}
                onClick={() => setSection(id)}
                className={cn(
                  "flex h-8 w-full items-center gap-[9px] rounded-lg px-2.5 text-left text-[13.5px] transition-colors",
                  "disabled:cursor-not-allowed disabled:opacity-60",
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
                {id === "rules" && directRules.length > 0 && (
                  <span className="ml-auto shrink-0 rounded-[5px] bg-secondary/80 px-1.5 text-[11px] font-medium leading-4 tabular-nums text-muted-foreground">
                    {directRules.length}
                  </span>
                )}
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
              {saveStatusText}
            </span>
          </div>
          {closeButton("size-8 rounded-lg")}
        </header>
        <div
          data-testid="edit-feed-scroll"
          className="flex min-h-0 flex-1 flex-col gap-3.5 overflow-y-auto px-5 pb-[22px] pt-[18px]"
        >
          {errorBanner}
          {paneContent}
        </div>
      </section>
    </div>
  );

  return (
    <>
      <Dialog open={open} onOpenChange={handleDialogOpenChange}>
        <DialogContent
          onInteractOutside={guardOutsideDismiss}
          onEscapeKeyDown={guardEscape}
          className={cn(
            "p-0 gap-0 overflow-hidden",
            isMobile
              ? "!inset-0 !translate-x-0 !translate-y-0 h-dvh w-full max-w-none max-h-none rounded-none border-0 bg-background shadow-none"
              : "w-[800px] max-w-[calc(100vw-32px)] h-[680px] max-h-[calc(100dvh-40px)] rounded-3xl border border-border/70 bg-background shadow-nf-md",
          )}
        >
          {isMobile ? (
            <div className="flex h-full min-h-0 flex-col">{mobileContent}</div>
          ) : (
            <div className="flex h-full min-h-0">{desktopContent}</div>
          )}
        </DialogContent>
      </Dialog>
      {isMCPFeed && (
        <MCPSubscriptionWizard
          open={mcpWizardOpen}
          onOpenChange={setMcpWizardOpen}
          servers={[]}
          editFeed={feed}
          onCreated={() => {
            void queryClient.invalidateQueries({ queryKey: ["feeds"] });
          }}
        />
      )}
    </>
  );
}