import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import {
  Alert,
  AlertDialog,
  Button,
  Chip,
  Input,
  Popover,
} from "@heroui/react";
import {
  startImportOPML,
  watchImportStatus,
  cancelImportOPML,
  exportOPML,
  importSettings,
  exportFullBackup,
  importFullBackup,
  clearAICache,
  clearAnubisCookies,
  clearIconCache,
  clearReadabilityCache,
  clearEntryCache,
  getCacheSettings,
  updateCacheSettings,
} from "@/api";
import type { BackupImportResult, BackupSection } from "@/api";
import {
  AlertCircle,
  ArrowUpDown,
  BookOpen,
  Check,
  CheckCircle2,
  ChevronDown,
  Download,
  FileText,
  Image as ImageIcon,
  KeyRound,
  ListChecks,
  Minus,
  Puzzle,
  Rss,
  Server,
  ShieldCheck,
  SlidersHorizontal,
  Sparkles,
  Trash2,
  Upload,
  type LucideIcon,
} from "lucide-react";
import {
  SectionCard,
  SettingRow,
} from "@/components/settings/settings-primitives";
import { MCPOutboundSection } from "@/components/settings/tabs/MCPOutboundSection";
import { OfflineReadingSection } from "@/components/settings/tabs/OfflineReadingSection";
import { pullSettingsFromServer } from "@/lib/settings-sync";
import type { ImportResult, ImportTask } from "@/types/api";
import type { CacheSettings, SettingsExportPayload } from "@/types/settings";

/**
 * 21 批：导入前先确认「这确实是本应用导出的设置文件」——
 * 后续的去重/白名单校验在后端（认不出的键会 400 并把键名带回来），
 * 这里只挡「随手选了张图片」这种明显不对的文件，别让用户白点一次。
 */
function isSettingsExportPayload(value: unknown): value is SettingsExportPayload {
  if (typeof value !== "object" || value === null) return false;
  const candidate = value as {
    version?: unknown;
    settings?: unknown;
  };
  return (
    typeof candidate.version === "number" &&
    typeof candidate.settings === "object" &&
    candidate.settings !== null
  );
}

/** 备份分区展示顺序（即下拉顺序）。 */
const BACKUP_SECTION_ORDER: BackupSection[] = [
  "subscriptions",
  "settings",
  "credentials",
  "plugins",
  "mcp",
];

/** 备份内容弹层里每个分区的图标（与标题同行显示）。 */
const BACKUP_SECTION_ICONS: Record<BackupSection, LucideIcon> = {
  subscriptions: Rss,
  settings: SlidersHorizontal,
  credentials: KeyRound,
  plugins: Puzzle,
  mcp: Server,
};

interface BackupDocumentLike {
  format?: unknown;
  version?: unknown;
  folders?: unknown;
  feeds?: unknown;
  settings?: unknown;
  plugins?: unknown;
  mcpServers?: unknown;
  sections?: unknown;
}

type PendingImport =
  | { kind: "backup"; name: string; file: File; sections: string[] }
  | { kind: "settings"; name: string; version: number; settings: Record<string, string> };

/** 清理缓存弹层可勾选的五类缓存，顺序即弹窗展示与逐项执行顺序。 */
type CacheKey = "entry" | "readability" | "icon" | "ai" | "anubis";

interface CacheItemResult {
  status: "success" | "error";
  message: string;
}

const CACHE_ITEM_ORDER: CacheKey[] = [
  "entry",
  "readability",
  "icon",
  "ai",
  "anubis",
];

/** 清理缓存弹层里每类缓存的图标（与标题同行显示）。 */
const CACHE_ITEM_ICONS: Record<CacheKey, LucideIcon> = {
  entry: FileText,
  readability: BookOpen,
  icon: ImageIcon,
  ai: Sparkles,
  anubis: ShieldCheck,
};

function isBackupDocument(value: unknown): value is BackupDocumentLike {
  if (typeof value !== "object" || value === null) return false;
  const c = value as BackupDocumentLike;
  return typeof c.format === "string" && typeof c.version === "number";
}

/** 老备份没有 sections 字段时，从实际内容推断分区。 */
function inferBackupSections(doc: BackupDocumentLike): BackupSection[] {
  const set = new Set<BackupSection>();
  if (Array.isArray(doc.folders) && doc.folders.length > 0) set.add("subscriptions");
  if (Array.isArray(doc.feeds) && doc.feeds.length > 0) set.add("subscriptions");
  if (
    doc.settings &&
    typeof doc.settings === "object" &&
    Object.keys(doc.settings as Record<string, unknown>).length > 0
  )
    set.add("settings");
  if (Array.isArray(doc.plugins) && doc.plugins.length > 0) set.add("plugins");
  if (Array.isArray(doc.mcpServers) && doc.mcpServers.length > 0) set.add("mcp");
  return BACKUP_SECTION_ORDER.filter((s) => set.has(s));
}

export function DataControl() {
  const { t } = useTranslation();
  const fileInputRef = useRef<HTMLInputElement>(null);
  const queryClient = useQueryClient();

  const [importResult, setImportResult] = useState<ImportResult | null>(null);
  const [importError, setImportError] = useState<string | null>(null);
  const [task, setTask] = useState<ImportTask | null>(null);

  // 清理缓存下拉：勾选的缓存类型 + 逐项执行结果。
  const [cachePopoverOpen, setCachePopoverOpen] = useState(false);
  const [selectedCacheKeys, setSelectedCacheKeys] = useState<ReadonlySet<CacheKey>>(
    () => new Set<CacheKey>(),
  );
  const [isClearingCache, setIsClearingCache] = useState(false);
  const [cacheItemResults, setCacheItemResults] = useState<
    Partial<Record<CacheKey, CacheItemResult>>
  >({});

  // 缓存保留设置：清理文章保留天数 / 已清理文章保留期
  // 用户要求：两项都是「改动即保存」，不再单独放保存按钮。
  const [cacheDraft, setCacheDraft] = useState<CacheSettings | null>(null);
  // 输入框单独存字符串，允许用户清空后重新输入；空串不会被当成 0 自动保存。
  const [cacheInputs, setCacheInputs] = useState({
    entry: "",
    tombstone: "",
  });
  const [cacheStatus, setCacheStatus] = useState<{
    kind: "saving" | "ok" | "error";
    text: string;
  } | null>(null);
  const lastSavedCacheRef = useRef("");
  const latestCacheRef = useRef("");
  const cacheSavingRef = useRef(false);
  const savingCacheRef = useRef("");

  const { data: cacheSettings } = useQuery({
    queryKey: ["cacheSettings"],
    queryFn: getCacheSettings,
    staleTime: 5 * 60 * 1000,
  });

  useEffect(() => {
    if (!cacheSettings) return;
    // 本地有未保存输入时，后台 refetch 不能把用户正在编辑的值覆盖掉。
    if (latestCacheRef.current !== lastSavedCacheRef.current) return;

    const serialized = JSON.stringify(cacheSettings);
    lastSavedCacheRef.current = serialized;
    latestCacheRef.current = serialized;
    setCacheDraft(cacheSettings);
    setCacheInputs({
      entry: String(cacheSettings.entryRetentionDays),
      tombstone: String(cacheSettings.tombstoneRetentionDays),
    });
  }, [cacheSettings]);

  // 改动后 500ms 自动保存。用户连续输入时只发最后一次；保存请求返回时若本地又改了，
  // 不能拿旧响应覆盖新草稿（否则数字会跳回去）。
  useEffect(() => {
    if (!cacheDraft) return;
    const serialized = JSON.stringify(cacheDraft);
    latestCacheRef.current = serialized;
    if (serialized === lastSavedCacheRef.current) return;

    const timer = window.setTimeout(async () => {
      // 同一时间只允许一个 PUT 在飞；若上一次还没回来，等它返回后如果值又变了，
      // 收尾分支会重新触发这一轮自动保存。
      if (cacheSavingRef.current) return;
      cacheSavingRef.current = true;
      savingCacheRef.current = serialized;
      setCacheStatus({
        kind: "saving",
        text: t("data_control.cache_retention_saving"),
      });
      try {
        const saved = await updateCacheSettings(cacheDraft);
        const savedSerialized = JSON.stringify(saved);
        lastSavedCacheRef.current = savedSerialized;
        if (latestCacheRef.current !== serialized) {
          // 这次响应对应的输入已经被用户改掉了。先把「服务器已保存的值」记下，
          // 再触发一次渲染，让当前草稿重新走一遍自动保存（否则用户改回旧值时，
          // 本地以为和已保存一致，服务器却停在这笔过期值上）。
          setCacheDraft((prev) => (prev ? { ...prev } : prev));
          return;
        }
        setCacheDraft(saved);
        setCacheInputs({
          entry: String(saved.entryRetentionDays),
          tombstone: String(saved.tombstoneRetentionDays),
        });
        setCacheStatus({
          kind: "ok",
          text: t("data_control.cache_retention_saved"),
        });
        queryClient.invalidateQueries({ queryKey: ["cacheSettings"] });
      } catch (err) {
        if (latestCacheRef.current !== serialized) {
          // 失败的是旧请求，当前草稿还要继续保存。
          setCacheDraft((prev) => (prev ? { ...prev } : prev));
          return;
        }
        const message =
          err instanceof Error
            ? err.message
            : t("data_control.cache_retention_save_failed");
        setCacheStatus({ kind: "error", text: message });
      } finally {
        cacheSavingRef.current = false;
        savingCacheRef.current = "";
      }
    }, 500);

    return () => window.clearTimeout(timer);
  }, [cacheDraft, queryClient, t]);

  // 卸载（切设置 tab / 关闭弹窗）时，把 500ms 防抖窗口内还没发的改动补发一次。
  useEffect(() => {
    return () => {
      if (
        !latestCacheRef.current ||
        latestCacheRef.current === lastSavedCacheRef.current
      ) {
        return;
      }
      // 同一笔值已经在飞时不用重复补发；只有卸载前又改了值才需要补。
      if (
        cacheSavingRef.current &&
        latestCacheRef.current === savingCacheRef.current
      ) {
        return;
      }
      try {
        const draft = JSON.parse(latestCacheRef.current) as CacheSettings;
        // 先把缓存写成最新草稿，避免重开设置页时又读到旧的 query 缓存。
        queryClient.setQueryData(["cacheSettings"], draft);
        void updateCacheSettings(draft)
          .then((saved) => {
            queryClient.setQueryData(["cacheSettings"], saved);
          })
          .catch(() => {
            queryClient.invalidateQueries({ queryKey: ["cacheSettings"] });
          });
      } catch {
        // 卸载阶段不再打扰用户；下次进入会从服务端重拉。
      }
    };
  }, [queryClient]);

  const isImporting = task?.status === "running";

  // Connect to SSE on mount to get current import status
  useEffect(() => {
    const cancel = watchImportStatus((t) => {
      setTask(t);

      if (t.status === "done" && t.result) {
        setImportResult(t.result);
        // Invalidate queries to refresh feed list
        queryClient.invalidateQueries({ queryKey: ["folders"] });
        queryClient.invalidateQueries({ queryKey: ["feeds"] });
        queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
      } else if (t.status === "error") {
        setImportError(t.error || "Import failed");
      }
    });

    return cancel;
  }, [queryClient]);

  const handleImportClick = () => {
    fileInputRef.current?.click();
  };

  const handleFileChange = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;

    setImportResult(null);
    setImportError(null);
    setTask(null);

    try {
      await startImportOPML(file);
      // SSE connection is already established in useEffect on mount
      // No need to create another one here - it will receive the updates
    } catch (err) {
      const message = err instanceof Error ? err.message : "Import failed";
      setImportError(message);
    } finally {
      // Reset file input
      if (fileInputRef.current) {
        fileInputRef.current.value = "";
      }
    }
  };

  const handleCancel = async () => {
    await cancelImportOPML();
  };

  const handleExport = async () => {
    try {
      await exportOPML();
    } catch {
      // Export error handled silently
    }
  };

  // ---------- 备份与恢复（设置 + 全量合并，多选分区） ----------

  const backupFileInputRef = useRef<HTMLInputElement>(null);
  const [selectedSections, setSelectedSections] = useState<Set<BackupSection>>(
    () => new Set<BackupSection>(["subscriptions", "settings", "plugins", "mcp"]),
  );
  const [isExportingBackup, setIsExportingBackup] = useState(false);
  const [exportOptionsOpen, setExportOptionsOpen] = useState(false);
  const [exportConfirmOpen, setExportConfirmOpen] = useState(false);
  const [pendingImport, setPendingImport] = useState<PendingImport | null>(null);
  const [isImportingBackup, setIsImportingBackup] = useState(false);
  const [backupImportResult, setBackupImportResult] =
    useState<BackupImportResult | null>(null);
  const [backupError, setBackupError] = useState<string | null>(null);

  const includeCredentials = selectedSections.has("credentials");

  const runExport = async () => {
    setIsExportingBackup(true);
    setBackupError(null);
    try {
      await exportFullBackup(
        BACKUP_SECTION_ORDER.filter((s) => selectedSections.has(s)),
      );
    } catch (err) {
      setBackupError(
        err instanceof Error
          ? err.message
          : t("data_control.export_full_backup_failed"),
      );
    } finally {
      setIsExportingBackup(false);
      setExportConfirmOpen(false);
      setExportOptionsOpen(false);
    }
  };

  const toggleSection = (section: BackupSection, next: boolean) => {
    setSelectedSections((prev) => {
      const nextSet = new Set(prev);
      if (next) nextSet.add(section);
      else nextSet.delete(section);
      return nextSet;
    });
  };

  // 分区选择弹层里点确认：没选内容先提示；勾了敏感凭证再走一次强确认。
  const handleExportOptionsConfirm = () => {
    if (selectedSections.size === 0) {
      setBackupError(t("data_control.backup_select_at_least_one"));
      return;
    }
    if (includeCredentials) {
      setExportOptionsOpen(false);
      setExportConfirmOpen(true);
      return;
    }
    void runExport();
  };

  const handlePickBackupFile = async (
    event: React.ChangeEvent<HTMLInputElement>,
  ) => {
    const file = event.target.files?.[0] ?? null;
    setBackupImportResult(null);
    setBackupError(null);
    try {
      if (!file) return;
      const parsed: unknown = JSON.parse(await file.text());
      if (isBackupDocument(parsed)) {
        setPendingImport({
          kind: "backup",
          name: file.name,
          file,
          sections: Array.isArray(parsed.sections)
            ? (parsed.sections as string[])
            : inferBackupSections(parsed),
        });
      } else if (isSettingsExportPayload(parsed)) {
        // 兼容旧版「设置备份」文件：仍按设置导入
        setPendingImport({
          kind: "settings",
          name: file.name,
          version: parsed.version,
          settings: parsed.settings as Record<string, string>,
        });
      } else {
        setBackupError(t("data_control.backup_invalid_file"));
      }
    } catch {
      setBackupError(t("data_control.backup_invalid_file"));
    } finally {
      if (backupFileInputRef.current) backupFileInputRef.current.value = "";
    }
  };

  const handleConfirmImportBackup = async () => {
    if (!pendingImport) return;
    setIsImportingBackup(true);
    setBackupError(null);
    try {
      if (pendingImport.kind === "settings") {
        const result = await importSettings({
          version: pendingImport.version,
          settings: pendingImport.settings,
        });
        setBackupImportResult({
          foldersCreated: 0,
          foldersSkipped: 0,
          feedsCreated: 0,
          feedsSkipped: 0,
          settingsApplied: result.imported,
          pluginsApplied: 0,
          mcpServersCreated: 0,
          mcpServersSkipped: 0,
        });
        await pullSettingsFromServer();
      } else {
        const result = await importFullBackup(pendingImport.file);
        setBackupImportResult(result);
      }
      setPendingImport(null);
      await queryClient.invalidateQueries();
    } catch (err) {
      setBackupError(
        err instanceof Error
          ? err.message
          : t("data_control.import_full_backup_failed"),
      );
      setPendingImport(null);
    } finally {
      setIsImportingBackup(false);
    }
  };

  const handleCacheOpenChange = (open: boolean) => {
    if (!open && isClearingCache) return;
    if (open) {
      setSelectedCacheKeys(new Set<CacheKey>());
      setCacheItemResults({});
    }
    setCachePopoverOpen(open);
  };

  const toggleCacheKey = (key: CacheKey, next: boolean) => {
    setSelectedCacheKeys((prev) => {
      const nextSet = new Set(prev);
      if (next) nextSet.add(key);
      else nextSet.delete(key);
      return nextSet;
    });
  };

  const allCacheSelected = selectedCacheKeys.size === CACHE_ITEM_ORDER.length;

  const toggleAllCacheKeys = (next: boolean) => {
    setSelectedCacheKeys(next ? new Set(CACHE_ITEM_ORDER) : new Set<CacheKey>());
  };

  /** 执行单项清理，返回用于展示的成功文案；失败原样抛出让上层记录错误。 */
  const runCacheItem = async (key: CacheKey): Promise<string> => {
    switch (key) {
      case "entry": {
        const result = await clearEntryCache();
        queryClient.invalidateQueries({ queryKey: ["entries"] });
        queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
        return t("data_control.cleared_count", { count: result.deleted });
      }
      case "readability": {
        const result = await clearReadabilityCache();
        return t("data_control.cleared_count", { count: result.deleted });
      }
      case "icon": {
        const result = await clearIconCache();
        return t("data_control.cleared_count", { count: result.deleted });
      }
      case "ai": {
        const result = await clearAICache();
        return t("data_control.cleared_ai_items", {
          summaries: result.summaries,
          translations: result.translations + result.listTranslations,
        });
      }
      case "anubis": {
        const result = await clearAnubisCookies();
        return t("data_control.cleared_count", { count: result.deleted });
      }
    }
  };

  const handleClearCacheConfirm = async () => {
    if (selectedCacheKeys.size === 0 || isClearingCache) return;
    setIsClearingCache(true);
    setCacheItemResults({});

    const picked = CACHE_ITEM_ORDER.filter((key) =>
      selectedCacheKeys.has(key),
    );
    for (const key of picked) {
      try {
        const message = await runCacheItem(key);
        setCacheItemResults((prev) => ({
          ...prev,
          [key]: { status: "success", message },
        }));
      } catch (err) {
        const message =
          err instanceof Error
            ? err.message
            : t("data_control.clear_failed");
        setCacheItemResults((prev) => ({
          ...prev,
          [key]: { status: "error", message },
        }));
      }
    }
    setIsClearingCache(false);
  };

  const patchCacheDraft = (patch: Partial<CacheSettings>) => {
    setCacheDraft((prev) => (prev ? { ...prev, ...patch } : prev));
  };

  return (
    <div className="flex flex-col gap-5">
      {/* 导入与导出 */}
      <SectionCard
        icon={<ArrowUpDown className="size-4" strokeWidth={1.75} />}
        title={t("data_control.import_export_group")}
        description={t("data_control.import_export_group_desc")}
      >
        <div className="divide-y divide-border/50">
          <SettingRow
            label={t("data_control.import_data")}
            hint={t("data_control.import_description")}
          >
            <input
              ref={fileInputRef}
              type="file"
              accept=".opml,.xml"
              className="hidden"
              onChange={handleFileChange}
            />
            <Button
              size="sm"
              variant="outline"
              isDisabled={isImporting}
              onPress={handleImportClick}
            >
              {isImporting ? (
                <>
                  <span className="size-3.5 animate-spin rounded-full border-2 border-current border-t-transparent" />
                  {t("data_control.importing")}
                </>
              ) : (
                <>
                  <Upload className="size-3.5" />
                  {t("data_control.select_file")}
                </>
              )}
            </Button>
          </SettingRow>
          <SettingRow
            label={t("data_control.export_data")}
            hint={t("data_control.export_description")}
          >
            <Button
              size="sm"
              variant="outline"
              onPress={() => void handleExport()}
            >
              <Download className="size-3.5" />
              {t("data_control.export")}
            </Button>
          </SettingRow>
          {/* 备份与恢复：整行字段选择「备份内容」，同排右侧只留「导入」按钮；
              点击「备份内容」展开下拉，勾选分区后在底部导出 */}
          <div className="flex items-center gap-2 px-1 py-2.5">
            <Popover.Root
              isOpen={exportOptionsOpen}
              onOpenChange={(open) => {
                setExportOptionsOpen(open);
                if (open) setBackupError(null);
              }}
            >
              <Popover.Trigger
                render={(triggerProps) => {
                  const { className: triggerClassName, ...rest } = triggerProps;
                  return (
                    <button
                      {...(rest as unknown as React.ButtonHTMLAttributes<HTMLButtonElement>)}
                      type="button"
                      className={`group flex h-auto min-w-0 flex-1 items-center justify-between gap-3 rounded-xl border border-border bg-background px-3.5 py-2 text-left outline-none transition-colors hover:bg-secondary/50 focus-visible:ring-2 focus-visible:ring-primary ${triggerClassName ?? ""}`}
                    >
                      <span className="flex min-w-0 items-center gap-3">
                        <span className="flex size-9 shrink-0 items-center justify-center rounded-lg bg-secondary text-muted-foreground">
                          <ListChecks className="size-4" />
                        </span>
                        <span className="flex min-w-0 flex-col">
                          <span className="text-sm font-medium text-foreground">
                            {t("data_control.backup_sections")}
                          </span>
                          <span className="truncate text-xs text-muted-foreground">
                            {selectedSections.size === 0
                              ? t("data_control.backup_select_at_least_one")
                              : BACKUP_SECTION_ORDER.filter((section) =>
                                  selectedSections.has(section),
                                )
                                  .map((section) =>
                                    t(`data_control.backup_section_${section}`),
                                  )
                                  .join(" · ")}
                          </span>
                        </span>
                      </span>
                      <span className="flex shrink-0 items-center gap-2">
                        <Chip
                          size="sm"
                          variant="tertiary"
                          className="border border-border tabular-nums text-muted-foreground"
                        >
                          {selectedSections.size}
                        </Chip>
                        <ChevronDown
                          className={`size-4 shrink-0 text-muted-foreground transition-transform duration-200 ${exportOptionsOpen ? "rotate-180" : ""}`}
                        />
                      </span>
                    </button>
                  );
                }}
              />
              <Popover.Content
              placement="bottom start"
              className="w-[28rem] max-w-[calc(100vw-2rem)] p-0"
            >
              <div data-testid="backup-dropdown" className="flex flex-col">
                <div className="border-b border-border/60 px-3.5 py-2.5">
                  <div className="text-sm font-medium text-foreground">
                    {t("data_control.backup_sections")}
                  </div>
                  <div className="mt-0.5 text-xs text-muted-foreground">
                    {t("data_control.backup_description")}
                  </div>
                </div>
                <div className="max-h-[min(50vh,20rem)] overflow-y-auto p-1.5">
                  <ul className="flex flex-col gap-0.5">
                    {BACKUP_SECTION_ORDER.map((section) => {
                      const Icon = BACKUP_SECTION_ICONS[section];
                      const selected = selectedSections.has(section);
                      const label = t(`data_control.backup_section_${section}`);
                      return (
                        <li key={section}>
                          <button
                            type="button"
                            role="checkbox"
                            aria-checked={selected}
                            aria-label={label}
                            onClick={() => toggleSection(section, !selected)}
                            className="flex w-full items-center gap-2.5 rounded-lg px-2 py-1.5 text-left outline-none transition-colors hover:bg-secondary/50 focus-visible:ring-2 focus-visible:ring-primary"
                          >
                            <span className="flex size-4 shrink-0 items-center justify-center text-muted-foreground">
                              {selected && (
                                <Check className="size-4" strokeWidth={2} />
                              )}
                            </span>
                            <span className="flex size-8 shrink-0 items-center justify-center rounded-lg bg-secondary text-muted-foreground">
                              <Icon className="size-4" />
                            </span>
                            <span className="flex min-w-0 flex-1 flex-col gap-0.5">
                              <span className="text-sm font-medium text-foreground">
                                {label}
                              </span>
                              <span className="text-xs text-muted-foreground">
                                {t(`data_control.backup_section_${section}_desc`)}
                              </span>
                            </span>
                          </button>
                        </li>
                      );
                    })}
                  </ul>
                  {includeCredentials && (
                    <div className="mx-2 mt-1.5 text-xs text-warning">
                      {t("data_control.backup_credentials_warning")}
                    </div>
                  )}
                </div>
                <div className="border-t border-border/60 p-2.5">
                  <Button
                    size="sm"
                    variant="primary"
                    className="w-full"
                    isDisabled={selectedSections.size === 0 || isExportingBackup}
                    onPress={handleExportOptionsConfirm}
                  >
                    {isExportingBackup ? (
                      <>
                        <span className="size-3.5 animate-spin rounded-full border-2 border-current border-t-transparent" />
                        {t("data_control.export")}
                      </>
                    ) : (
                      <>
                        <Download className="size-3.5" />
                        {t("data_control.export")}
                      </>
                    )}
                  </Button>
                </div>
              </div>
              </Popover.Content>
            </Popover.Root>
            <Button
              type="button"
              size="sm"
              variant="outline"
              className="shrink-0"
              isDisabled={isImportingBackup}
              onPress={() => backupFileInputRef.current?.click()}
            >
              <Upload className="size-3.5" />
              {t("data_control.backup_import")}
            </Button>
            <input
              ref={backupFileInputRef}
              type="file"
              accept="application/json,.json"
              className="hidden"
              onChange={handlePickBackupFile}
            />
          </div>
        </div>

        {(isImporting ||
          (task && task.status === "cancelled") ||
          importResult ||
          importError) && (
          <div className="space-y-2 border-t border-border/50 px-1 py-2.5">
            {/* 导入进度 */}
            {isImporting && task && task.total > 0 && (
              <div className="space-y-2">
                <div className="flex items-center gap-2">
                  <div className="h-2 flex-1 overflow-hidden rounded-full bg-secondary">
                    <div
                      className="h-full bg-primary transition-all duration-300"
                      style={{ width: `${(task.current / task.total) * 100}%` }}
                    />
                  </div>
                  <Button
                    size="sm"
                    variant="ghost"
                    onPress={() => void handleCancel()}
                    className="h-6 min-w-0 px-2 text-xs text-muted-foreground"
                  >
                    {t("data_control.stop")}
                  </Button>
                </div>
                <div className="text-xs text-muted-foreground">
                  {task.feed
                    ? `${task.feed} (${task.current}/${task.total})`
                    : `${task.current}/${task.total}`}
                </div>
              </div>
            )}

            {/* 导入被停止 */}
            {task && task.status === "cancelled" && (
              <Alert status="warning" className="items-start">
                <Alert.Indicator>
                  <AlertCircle className="size-4" />
                </Alert.Indicator>
                <Alert.Content>
                  <Alert.Title className="text-sm text-foreground">
                    {t("data_control.import_stopped")}
                  </Alert.Title>
                  <Alert.Description className="text-xs">
                    {t("data_control.imported_progress", {
                      current: task.current,
                      total: task.total,
                    })}
                  </Alert.Description>
                </Alert.Content>
              </Alert>
            )}

            {/* 导入结果 */}
            {importResult && (
              <Alert status="success" className="items-start">
                <Alert.Indicator>
                  <CheckCircle2 className="size-4" />
                </Alert.Indicator>
                <Alert.Content>
                  <Alert.Title className="text-sm text-foreground">
                    {t("data_control.import_success")}
                  </Alert.Title>
                  <Alert.Description className="text-xs">
                    <ul className="space-y-0.5">
                      <li>
                        {t("data_control.folders_created", {
                          count: importResult.foldersCreated,
                        })}
                      </li>
                      <li>
                        {t("data_control.feeds_created", {
                          count: importResult.feedsCreated,
                        })}
                      </li>
                      {(importResult.foldersSkipped > 0 ||
                        importResult.feedsSkipped > 0) && (
                        <li>
                          {t("data_control.skipped_items", {
                            foldersSkipped: importResult.foldersSkipped,
                            feedsSkipped: importResult.feedsSkipped,
                          })}
                        </li>
                      )}
                    </ul>
                  </Alert.Description>
                </Alert.Content>
              </Alert>
            )}

            {/* 导入失败 */}
            {importError && (
              <Alert status="danger" className="items-start">
                <Alert.Indicator>
                  <AlertCircle className="size-4" />
                </Alert.Indicator>
                <Alert.Content>
                  <Alert.Title className="text-sm text-foreground">
                    {t("data_control.import_failed")}
                  </Alert.Title>
                  <Alert.Description className="break-words text-xs">
                    {importError}
                  </Alert.Description>
                </Alert.Content>
              </Alert>
            )}
          </div>
        )}

        {(backupImportResult !== null || backupError) && (
          <div className="space-y-2 border-t border-border/50 px-1 py-2.5">
            {backupImportResult !== null && (
              <Alert status="success" className="items-start">
                <Alert.Indicator>
                  <CheckCircle2 className="size-4" />
                </Alert.Indicator>
                <Alert.Content>
                  <Alert.Title className="text-sm text-foreground">
                    {t("data_control.import_full_backup_success", {
                      folders: backupImportResult.foldersCreated,
                      feeds: backupImportResult.feedsCreated,
                      settings: backupImportResult.settingsApplied,
                    })}
                  </Alert.Title>
                </Alert.Content>
              </Alert>
            )}
            {backupError && (
              <Alert status="danger" className="items-start">
                <Alert.Indicator>
                  <AlertCircle className="size-4" />
                </Alert.Indicator>
                <Alert.Content>
                  <Alert.Title className="text-sm text-foreground">
                    {t("data_control.backup_import_failed")}
                  </Alert.Title>
                  <Alert.Description className="break-all text-xs">
                    {backupError}
                  </Alert.Description>
                </Alert.Content>
              </Alert>
            )}
          </div>
        )}
      </SectionCard>

      {/* 出向：Krss 自己当 MCP 服务器（第五批折叠卡保持原样） */}
      <MCPOutboundSection />

      {/* 离线阅读：本地缓存正文 / 列表，离线写操作联网回放 */}
      <OfflineReadingSection />

      {/* 清理缓存 */}
      <SectionCard
        icon={<Trash2 className="size-4" strokeWidth={1.75} />}
        title={t("data_control.clear_cache")}
        description={t("data_control.clear_cache_desc")}
      >
        <div className="divide-y divide-border/50">
          <SettingRow
            label={t("data_control.cache_entry_retention_label")}
            hint={t("data_control.cache_entry_retention_hint")}
          >
            <div className="flex items-center gap-1.5">
              <Input
                type="number"
                min={0}
                step={1}
                value={cacheInputs.entry}
                onChange={(e) => {
                  const raw = e.target.value;
                  setCacheInputs((prev) => ({ ...prev, entry: raw }));
                  // 空串只是输入中间态，不能当成 0（0 表示全部清理）。
                  if (raw.trim() === "") return;
                  const v = Number(raw);
                  if (!Number.isFinite(v) || v < 0) return;
                  patchCacheDraft({ entryRetentionDays: Math.trunc(v) });
                }}
                onBlur={() =>
                  setCacheInputs((prev) => ({
                    ...prev,
                    entry: String(cacheDraft?.entryRetentionDays ?? 0),
                  }))
                }
                aria-label={t("data_control.cache_entry_retention_label")}
                className="w-24"
              />
              <span className="text-xs text-muted-foreground">
                {t("data_control.cache_retention_unit")}
              </span>
            </div>
          </SettingRow>
          <SettingRow
            label={t("data_control.cache_tombstone_retention_label")}
            hint={t("data_control.cache_tombstone_retention_hint")}
          >
            <div className="flex items-center gap-1.5">
              <Input
                type="number"
                min={0}
                step={1}
                value={cacheInputs.tombstone}
                onChange={(e) => {
                  const raw = e.target.value;
                  setCacheInputs((prev) => ({ ...prev, tombstone: raw }));
                  // 空串只是输入中间态，不能当成 0（0 表示永久保留）。
                  if (raw.trim() === "") return;
                  const v = Number(raw);
                  if (!Number.isFinite(v) || v < 0) return;
                  patchCacheDraft({ tombstoneRetentionDays: Math.trunc(v) });
                }}
                onBlur={() =>
                  setCacheInputs((prev) => ({
                    ...prev,
                    tombstone: String(cacheDraft?.tombstoneRetentionDays ?? 0),
                  }))
                }
                aria-label={t("data_control.cache_tombstone_retention_label")}
                className="w-24"
              />
              <span className="text-xs text-muted-foreground">
                {t("data_control.cache_retention_unit")}
              </span>
            </div>
          </SettingRow>
          {/* 清理缓存：与「备份内容」同一套整行字段样式，点击展开下拉勾选五类缓存并在底部清理 */}
          <Popover.Root
            isOpen={cachePopoverOpen}
            onOpenChange={handleCacheOpenChange}
          >
            <div className="px-1 py-2.5">
              <Popover.Trigger
                render={(triggerProps) => {
                  const { className: triggerClassName, ...rest } = triggerProps;
                  return (
                    <button
                      {...(rest as unknown as React.ButtonHTMLAttributes<HTMLButtonElement>)}
                      type="button"
                      className={`group flex h-auto w-full items-center justify-between gap-3 rounded-xl border border-border bg-background px-3.5 py-2 text-left outline-none transition-colors hover:bg-secondary/50 focus-visible:ring-2 focus-visible:ring-primary ${triggerClassName ?? ""}`}
                    >
                      <span className="flex min-w-0 items-center gap-3">
                        <span className="flex size-9 shrink-0 items-center justify-center rounded-lg bg-secondary text-muted-foreground">
                          <Trash2 className="size-4" />
                        </span>
                        <span className="flex min-w-0 flex-col">
                          <span className="text-sm font-medium text-foreground">
                            {t("data_control.cache_action_label")}
                          </span>
                          <span className="truncate text-xs text-muted-foreground">
                            {t("data_control.cache_action_hint")}
                          </span>
                        </span>
                      </span>
                      <span className="flex shrink-0 items-center gap-2">
                        <Chip
                          size="sm"
                          variant="tertiary"
                          className="border border-border tabular-nums text-muted-foreground"
                        >
                          {CACHE_ITEM_ORDER.length}
                        </Chip>
                        <ChevronDown
                          className={`size-4 shrink-0 text-muted-foreground transition-transform duration-200 ${cachePopoverOpen ? "rotate-180" : ""}`}
                        />
                      </span>
                    </button>
                  );
                }}
              />
            </div>
            <Popover.Content
              placement="bottom start"
              className="w-[30rem] max-w-[calc(100vw-2rem)] p-0"
            >
              <div data-testid="cache-dropdown" className="flex flex-col">
                <div className="border-b border-border/60 px-3.5 py-2.5">
                  <div className="text-sm font-medium text-foreground">
                    {t("data_control.cache_dialog_title")}
                  </div>
                  <div className="mt-0.5 text-xs text-muted-foreground">
                    {t("data_control.cache_dialog_description")}
                  </div>
                </div>
                <div className="max-h-[min(52vh,22rem)] space-y-2 overflow-y-auto px-3.5 py-2.5">
                  <button
                    type="button"
                    role="checkbox"
                    aria-checked={
                      allCacheSelected
                        ? true
                        : selectedCacheKeys.size > 0
                          ? "mixed"
                          : false
                    }
                    aria-label={t("data_control.cache_select_all")}
                    disabled={isClearingCache}
                    onClick={() => toggleAllCacheKeys(!allCacheSelected)}
                    className="flex w-full items-center gap-2.5 rounded-lg px-2 py-1.5 text-left text-sm text-foreground outline-none transition-colors hover:bg-secondary/50 focus-visible:ring-2 focus-visible:ring-primary disabled:pointer-events-none disabled:opacity-50"
                  >
                    <span className="flex size-4 shrink-0 items-center justify-center text-muted-foreground">
                      {allCacheSelected ? (
                        <Check className="size-4" strokeWidth={2} />
                      ) : selectedCacheKeys.size > 0 ? (
                        <Minus className="size-4" strokeWidth={2} />
                      ) : null}
                    </span>
                    {t("data_control.cache_select_all")}
                  </button>
                  <ul className="space-y-1">
                    {CACHE_ITEM_ORDER.map((key) => {
                      const Icon = CACHE_ITEM_ICONS[key];
                      const selected = selectedCacheKeys.has(key);
                      const label = t(`data_control.cache_item_${key}_title`);
                      return (
                        <li key={key}>
                          <button
                            type="button"
                            role="checkbox"
                            aria-checked={selected}
                            aria-label={label}
                            disabled={isClearingCache}
                            onClick={() => toggleCacheKey(key, !selected)}
                            className="flex w-full items-center gap-2.5 rounded-lg px-2 py-1.5 text-left outline-none transition-colors hover:bg-secondary/50 focus-visible:ring-2 focus-visible:ring-primary disabled:pointer-events-none disabled:opacity-50"
                          >
                            <span className="flex size-4 shrink-0 items-center justify-center text-muted-foreground">
                              {selected && (
                                <Check className="size-4" strokeWidth={2} />
                              )}
                            </span>
                            <span className="flex size-8 shrink-0 items-center justify-center rounded-lg bg-secondary text-muted-foreground">
                              <Icon className="size-4" />
                            </span>
                            <span className="flex min-w-0 flex-1 flex-col gap-0.5">
                              <span className="text-sm font-medium text-foreground">
                                {label}
                              </span>
                              <span className="text-xs text-muted-foreground">
                                {t(`data_control.cache_item_${key}_desc`)}
                              </span>
                            </span>
                          </button>
                        </li>
                      );
                    })}
                  </ul>
                  {Object.keys(cacheItemResults).length > 0 && (
                    <ul className="space-y-1.5">
                      {CACHE_ITEM_ORDER.filter(
                        (key) => cacheItemResults[key],
                      ).map((key) => {
                        const result = cacheItemResults[key];
                        if (!result) return null;
                        const isError = result.status === "error";
                        return (
                          <li
                            key={key}
                            className={
                              "rounded-lg border p-2 text-xs dark:border-red-900 dark:bg-red-950 " +
                              (isError
                                ? "border-red-200 bg-red-50 text-red-700 dark:text-red-300"
                                : "border-green-200 bg-green-50 text-green-700 dark:text-green-300")
                            }
                          >
                            <span className="font-medium">
                              {t(`data_control.cache_item_${key}_title`)}
                            </span>
                            <span className="ms-1">{result.message}</span>
                          </li>
                        );
                      })}
                    </ul>
                  )}
                </div>
                <div className="border-t border-border/60 p-2.5">
                  <Button
                    size="sm"
                    variant="danger"
                    className="w-full"
                    isDisabled={
                      selectedCacheKeys.size === 0 || isClearingCache
                    }
                    onPress={() => void handleClearCacheConfirm()}
                  >
                    {isClearingCache ? (
                      <>
                        <span className="size-3.5 animate-spin rounded-full border-2 border-current border-t-transparent" />
                        {t("data_control.clearing")}
                      </>
                    ) : (
                      <>
                        <Trash2 className="size-3.5" />
                        {t("data_control.cache_confirm", {
                          count: selectedCacheKeys.size,
                        })}
                      </>
                    )}
                  </Button>
                </div>
              </div>
            </Popover.Content>
          </Popover.Root>
        </div>
        {cacheStatus && (
          <div
            className="flex items-center justify-end px-1 py-1.5 text-xs"
            aria-live="polite"
          >
            <span
              className={
                cacheStatus.kind === "error"
                  ? "text-destructive"
                  : cacheStatus.kind === "saving"
                    ? "text-muted-foreground"
                    : "text-success"
              }
            >
              {cacheStatus.text}
            </span>
          </div>
        )}
      </SectionCard>

      {/* 导出确认：勾了敏感凭证 → 明文导出，强提醒 */}
      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={exportConfirmOpen}
          onOpenChange={(open) => !open && setExportConfirmOpen(false)}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-lg">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("data_control.backup_export_confirm_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="text-sm text-muted-foreground">
                  {t("data_control.backup_export_confirm_body")}
                </div>
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => setExportConfirmOpen(false)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="danger"
                  isDisabled={isExportingBackup}
                  onPress={() => void runExport()}
                >
                  {t("data_control.backup_export_confirm")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>

      {/* 导入预览：按文件实际包含的分区恢复 */}
      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={pendingImport !== null}
          onOpenChange={(open) => !open && setPendingImport(null)}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-lg">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("data_control.backup_import_confirm_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="text-sm text-muted-foreground">
                  {t("data_control.backup_import_confirm_body")}
                </div>
                {pendingImport && (
                  <div className="mt-3 space-y-1.5 rounded-lg border border-border/60 p-3 text-sm">
                    <div className="break-all text-xs text-muted-foreground">
                      {pendingImport.name}
                    </div>
                    {pendingImport.kind === "settings" ? (
                      <div className="font-medium">
                        {t("data_control.backup_section_settings")} ·{" "}
                        {t("data_control.backup_settings_count", {
                          count: Object.keys(pendingImport.settings).length,
                        })}
                      </div>
                    ) : (
                      <div className="flex flex-wrap gap-1.5">
                        {pendingImport.sections.length === 0 && (
                          <span className="text-muted-foreground">
                            {t("data_control.backup_sections_empty")}
                          </span>
                        )}
                        {pendingImport.sections.map((section) => (
                          <span
                            key={section}
                            className="rounded-full bg-secondary px-2 py-0.5 text-xs"
                          >
                            {t(`data_control.backup_section_${section}`)}
                          </span>
                        ))}
                      </div>
                    )}
                  </div>
                )}
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => setPendingImport(null)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  isDisabled={isImportingBackup}
                  onPress={() => void handleConfirmImportBackup()}
                >
                  {t("data_control.backup_import_confirm")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>
    </div>
  );
}
