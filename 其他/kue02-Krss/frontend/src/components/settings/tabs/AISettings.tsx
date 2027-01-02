import { useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { Reorder } from "framer-motion";
import { useTranslation } from "react-i18next";
import {
  Check,
  ChevronDown,
  ChevronRight,
  GripVertical,
  Layers,
  Pencil,
  Plus,
  Radar,
  SlidersHorizontal,
  Sparkles,
  Trash2,
  X,
} from "lucide-react";
import {
  Button,
  Input,
  Radio,
  RadioGroup,
  Spinner,
  ToggleButton,
  ToggleButtonGroup,
  Tooltip,
  TooltipContent,
  TooltipTrigger,
} from "@heroui/react";
import { SegmentedControl } from "@/components/ui/segmented-control";
import { useSettingsDirty } from "@/stores/settings-dirty-store";
import {
  getAISettings,
  updateAISettings,
  testAIConnection,
  listAIModels,
  ApiError,
} from "@/api";
import { cn } from "@/lib/utils";
import { AreaMount } from "@/plugins/AreaHost";
import {
  describeEffectiveAIScene,
  resolveEffectiveAIScene,
  type AISceneKey,
} from "@/lib/ai-scenes";
import { Switch } from "@/components/ui/switch";
import { Select } from "@/components/ui/select";
import type { SelectOption } from "@/components/ui/select";
import {
  GroupLabel,
  InfoHint,
  SectionCard,
  SettingRow,
  SettingsSubTabsLayout,
} from "@/components/settings/settings-primitives";
import { MCPServersSection } from "@/components/settings/tabs/MCPServersSection";
import { EmbeddingSettingsSection } from "@/components/settings/tabs/EmbeddingSettingsSection";
import { SpeechSettings } from "@/components/settings/tabs/SpeechSettings";
import { useUISettingKey } from "@/hooks/useUISettings";
import { listVoices } from "@/lib/speech/browser-speech-engine";
import type {
  AIProvider,
  AIProviderConfig,
  AISettings as AISettingsType,
  RequestOptions,
} from "@/types/settings";
import { showToast } from "@/stores/toast-store";
import {
  canBeActiveProvider,
  nextActiveAfterProviderSave,
} from "@/components/settings/tabs/aiProviderRules";

/** 自动保存的防抖间隔（行为区整块自动保存，拍板 ~800ms） */
const AUTO_SAVE_DELAY_MS = 800;

/** 折叠卡（草图 B `.expander`）：标题 + 当前状态摘要 + 右侧计数，整行可点，默认收起 */
function SettingsCollapsible({
  title,
  summary,
  count,
  expanded,
  onToggle,
  bodyId,
  testId,
  children,
}: {
  title: string;
  summary?: string;
  count?: string;
  expanded: boolean;
  onToggle: () => void;
  bodyId: string;
  testId?: string;
  children: ReactNode;
}) {
  return (
    <section
      className="overflow-hidden rounded-2xl border border-border/60 bg-card/30 shadow-nf-sm"
      data-testid={testId}
    >
      <button
        type="button"
        aria-expanded={expanded}
        aria-controls={bodyId}
        onClick={onToggle}
        className="flex w-full items-center gap-2 px-4 py-3.5 text-left transition-colors hover:bg-secondary/30 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring"
      >
        <ChevronRight
          className={cn(
            "size-4 shrink-0 text-muted-foreground transition-transform duration-150",
            expanded && "rotate-90",
          )}
          aria-hidden="true"
        />
        <span className="flex min-w-0 flex-1 flex-col">
          <span className="text-sm font-semibold text-foreground">{title}</span>
          {summary && (
            <span className="truncate text-xs text-muted-foreground">
              {summary}
            </span>
          )}
        </span>
        {count && (
          <span className="shrink-0 rounded-md bg-secondary/60 px-2 py-0.5 text-xs tabular-nums text-muted-foreground">
            {count}
          </span>
        )}
      </button>
      {expanded && (
        <div
          id={bodyId}
          className="divide-y divide-border/50 border-t border-border/50 px-3 py-1.5"
        >
          {children}
        </div>
      )}
    </section>
  );
}

function formatRequestOptions(
  value: RequestOptions | null | undefined,
): string {
  if (!value || Object.keys(value).length === 0) return "";
  return JSON.stringify(value, null, 2);
}

function parseRequestOptions(
  value: string,
): { ok: true; value: RequestOptions } | { ok: false; error: string } {
  const trimmed = value.trim();
  if (!trimmed) return { ok: true, value: {} };

  try {
    const parsed: unknown = JSON.parse(trimmed);
    if (
      parsed === null ||
      typeof parsed !== "object" ||
      Array.isArray(parsed)
    ) {
      return { ok: false, error: "request options must be a JSON object" };
    }
    return { ok: true, value: parsed as RequestOptions };
  } catch {
    return { ok: false, error: "invalid JSON" };
  }
}

/** 本机地址：容器化部署时后端的 127.0.0.1 指的是容器自己（后端会自动改用 host.docker.internal） */
function isLoopbackBaseUrl(raw: string): boolean {
  const value = raw.trim().toLowerCase();
  return (
    value.includes("//localhost") ||
    value.includes("//127.0.0.1") ||
    value.includes("//[::1]") ||
    value.includes("//::1")
  );
}

/** 从 Base URL 里取主机名，列表副行里展示；不是合法地址时返回 null（不显示）。 */
function providerHost(url: string): string | null {
  const trimmed = url.trim();
  if (!trimmed) return null;
  try {
    return new URL(trimmed).host;
  } catch {
    return null;
  }
}

/** 提供商头像位里的字母：取展示名首字符，空名回落 A。 */
function providerGlyph(name: string): string {
  return Array.from(name.trim())[0]?.toUpperCase() ?? "A";
}

/** 某份提供商可用的模型库：优先 models，老数据没有就退回默认模型。 */
function providerModels(entry: AIProviderConfig): string[] {
  if (entry.models && entry.models.length > 0) return entry.models;
  return entry.model ? [entry.model] : [];
}

/** 去重、去空白；保证默认模型在库里（有的话）。 */
function normalizeModels(defaultModel: string, models: string[]): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  const push = (value: string) => {
    const v = value.trim();
    if (!v || seen.has(v)) return;
    seen.add(v);
    out.push(v);
  };
  const def = defaultModel.trim();
  if (def) push(def);
  models.forEach(push);
  return out;
}

/** 提供商编辑草稿（新建时 id 为 null） */
interface ProviderDraft {
  id: string | null;
  name: string;
  provider: AIProvider;
  baseUrl: string;
  apiKey: string;
  /** 默认模型：当前使用该提供商、或分场景只写到 provider:<id> 时用它 */
  model: string;
  /** 模型库（含默认模型） */
  models: string[];
  requestOptionsText: string;
}

function draftOf(entry: AIProviderConfig): ProviderDraft {
  return {
    id: entry.id,
    name: entry.name,
    provider: entry.provider,
    baseUrl: entry.baseUrl,
    apiKey: entry.apiKey,
    model: entry.model,
    models: providerModels(entry),
    requestOptionsText: formatRequestOptions(entry.requestOptions),
  };
}

function emptyDraft(defaultName: string): ProviderDraft {
  return {
    id: null,
    name: defaultName,
    provider: "compatible",
    baseUrl: "",
    apiKey: "",
    model: "",
    models: [],
    requestOptionsText: "",
  };
}

/** 提供商草稿快照（dirty 判定） */
function draftSnapshot(draft: ProviderDraft): string {
  return JSON.stringify([
    draft.id,
    draft.name,
    draft.provider,
    draft.baseUrl,
    draft.apiKey,
    draft.model,
    draft.models,
    draft.requestOptionsText,
  ]);
}

/** 行为区快照（自动保存的比较对象；只含行为字段，提供商表单改动不触发它） */
function behaviorSnapshotOf(settings: AISettingsType): string {
  return JSON.stringify([
    settings.summaryLanguage,
    settings.translateChannel,
    settings.translateChannels ?? [],
    settings.translationDisplayMode ?? "translated",
    settings.fallbackToModel,
    settings.useProxy,
    settings.autoTranslate,
    settings.autoSummary,
    settings.entryBriefEnabled !== false,
    settings.rateLimit,
    settings.sceneTranslate ?? "",
    settings.sceneSummary ?? "",
    settings.sceneAutomation ?? "",
    settings.sceneQuality ?? "",
    settings.sceneRecommendProfile ?? "",
    settings.sceneRecommendJudge ?? "",
    settings.sceneEmbedding ?? "",
    settings.embeddingScopeDays ?? 90,
    settings.embeddingMaxEntries ?? 20000,
    settings.embeddingBatchSize ?? 10,
    settings.embeddingTextChars ?? 3000,
    settings.embeddingQueryPrefix ?? "",
    settings.embeddingDocPrefix ?? "",
    settings.embeddingMinSimilarity ?? 0.3,
  ]);
}

export function AISettings() {
  const { t } = useTranslation();

  const PROVIDERS: { value: AIProvider; label: string }[] = useMemo(
    () => [
      { value: "openai", label: t("ai_settings.provider_openai") },
      { value: "anthropic", label: t("ai_settings.provider_anthropic") },
      { value: "compatible", label: t("ai_settings.provider_compatible") },
      { value: "typesafe", label: t("ai_settings.provider_typesafe") },
    ],
    [t],
  );

  const SUMMARY_LANGUAGE_OPTIONS: { value: string; label: string }[] = useMemo(
    () => [
      { value: "zh-CN", label: t("ai_settings.lang_zh_cn") },
      { value: "zh-TW", label: t("ai_settings.lang_zh_tw") },
      { value: "en-US", label: t("ai_settings.lang_en") },
      { value: "ja", label: t("ai_settings.lang_ja") },
      { value: "ko", label: t("ai_settings.lang_ko") },
      { value: "es", label: t("ai_settings.lang_es") },
      { value: "fr", label: t("ai_settings.lang_fr") },
      { value: "de", label: t("ai_settings.lang_de") },
    ],
    [t],
  );

  const queryClient = useQueryClient();
  const [settings, setSettings] = useState<AISettingsType | null>(null);
  // 翻译通道候选只来自插件 Provider（`plugin:<pluginId>.<providerId>`）；内置免 key 通道已迁入插件。
  const [translatePluginProviders, setTranslatePluginProviders] = useState<
    Array<{ pluginId: string; id: string; label: string }>
  >([]);
  const [providers, setProviders] = useState<AIProviderConfig[]>([]);
  const [activeProviderId, setActiveProviderId] = useState<string>("");
  /** 正在编辑的提供商草稿：null = 弹窗关闭；id=null 表示新建 */
  const [draft, setDraft] = useState<ProviderDraft | null>(null);
  const [draftBaseline, setDraftBaseline] = useState<string | null>(null);
  /** 提供商编辑弹窗当前步骤：先填连接信息，再挑模型 */
  const [providerStep, setProviderStep] = useState<"connection" | "models">(
    "connection",
  );
  /** 请求参数（高级）折叠，默认收起 */
  const [requestOptionsOpen, setRequestOptionsOpen] = useState(false);
  /** 待确认删除的提供商 */
  const [pendingDeleteProvider, setPendingDeleteProvider] = useState<{
    id: string;
    name: string;
  } | null>(null);
  const [probeChoices, setProbeChoices] = useState<string[] | null>(null);
  const [probeError, setProbeError] = useState<string | null>(null);
  const [newModelInput, setNewModelInput] = useState("");
  const [isProbing, setIsProbing] = useState(false);
  const [isLoading, setIsLoading] = useState(true);
  const [isSaving, setIsSaving] = useState(false);
  const [isTesting, setIsTesting] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [successMessage, setSuccessMessage] = useState<string | null>(null);
  const [testResult, setTestResult] = useState<{
    success: boolean;
    message?: string;
    error?: string;
  } | null>(null);
  /** 行为区自动保存的状态（行内反馈） */
  const [autoSaveState, setAutoSaveState] = useState<
    "idle" | "saving" | "saved" | "error"
  >("idle");
  const behaviorBaselineRef = useRef<string | null>(null);
  const providerDirtyRef = useRef(false);
  /** 行内提供商编辑区：打开/切换时滚到可见位置并接管焦点 */
  const providerEditorRef = useRef<HTMLDivElement | null>(null);
  /** 行内删除确认条的「取消」按钮：展开后自动聚焦，Esc 可取消 */
  const deleteCancelRef = useRef<HTMLButtonElement | null>(null);
  /** 分场景模型区块容器 */
  const sceneSectionRef = useRef<HTMLDivElement | null>(null);

  // AI 设置子标签（模型 / 行为）：切换不卸载本组件，提供商草稿与未保存的行为改动都保留
  const [aiSubTab, setAiSubTab] = useState<"models" | "behavior">("models");
  const aiBodyRef = useRef<HTMLDivElement>(null);
  // 行为页折叠卡，默认收起；展开/收起只切显隐，不卸载控件状态
  const [advancedOpen, setAdvancedOpen] = useState(false);
  const [speechOpen, setSpeechOpen] = useState(false);
  // 朗读折叠卡摘要：当前引擎 / 语音 / 语速（语音留空 = 系统默认）
  const ttsEngine = useUISettingKey("ttsEngine");
  const ttsRate = useUISettingKey("ttsRate");
  const ttsVoiceURI = useUISettingKey("ttsVoiceURI");

  const realProviders = providers.filter((item) => !item.placeholder);
  const activeProvider =
    realProviders.find((item) => item.id === activeProviderId) ?? null;
  const noUsableActive = !activeProviderId || !activeProvider;
  const hasUsableModel = !!settings?.model.trim();

  const draftRequestOptions = draft
    ? parseRequestOptions(draft.requestOptionsText)
    : ({ ok: true, value: {} } as const);
  const draftRequestOptionsError = draftRequestOptions.ok
    ? null
    : t("ai_settings.request_options_invalid");

  useEffect(() => {
    let cancelled = false;
    // 动态加载：设置页单测会整体 mock @/api，静态引入插件 API 会连带失败；
    // 拉取失败不影响 AI 设置本身，只是不显示插件翻译通道。
    import("@/plugins/api")
      .then(({ fetchProviders }) => fetchProviders("translate"))
      .then((list) => {
        if (!cancelled) setTranslatePluginProviders(list);
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, []);

  useEffect(() => {
    loadSettings();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const loadSettings = async () => {
    setIsLoading(true);
    setError(null);
    try {
      const data = await getAISettings();
      setSettings(data);

      const list =
        data.providers && data.providers.length > 0
          ? data.providers
          : [
              {
                id: "default",
                name: data.provider,
                provider: data.provider,
                baseUrl: data.baseUrl,
                model: data.model,
                apiKey: data.apiKey,
                requestOptions: data.requestOptions,
                placeholder: true,
              },
            ];
      const active = data.activeProviderId || "";
      setProviders(list);
      setActiveProviderId(active);
      setDraft(null);
      behaviorBaselineRef.current = behaviorSnapshotOf(data);
    } catch (err) {
      if (err instanceof ApiError) {
        setError(err.message);
      } else {
        setError(t("ai_settings.failed_to_load"));
      }
    } finally {
      setIsLoading(false);
    }
  };

  const handleChange = (
    field: keyof AISettingsType,
    value: string | boolean | number | RequestOptions | string[],
  ) => {
    if (!settings) return;
    setSettings({ ...settings, [field]: value } as AISettingsType);
    setSuccessMessage(null);
    setTestResult(null);
  };

  // 翻译通道全部来自插件 provider（plugin:<pluginId>.<providerId>）；内置免 key 通道已迁入插件。
  // 顺序即轮询顺序，全部失败后再回退模型。
  const translateFreeOnly = settings?.sceneTranslate === "free";
  const pluginTranslateOptions = useMemo(
    () =>
      translatePluginProviders.map((provider) => ({
        channel: `plugin:${provider.pluginId}.${provider.id}`,
        label: provider.label,
      })),
    [translatePluginProviders],
  );
  const availableChannelSet = useMemo(
    () => new Set(pluginTranslateOptions.map((option) => option.channel)),
    [pluginTranslateOptions],
  );
  // 保留全部已选通道（含插件暂时停用/未授权的）：仅运行期由后端过滤不可用通道，
  // 重新启用插件后配置自动恢复，不能在打开设置页时把通道删掉。
  const translateChannels = settings?.translateChannels ?? [];
  const selectedChannelSet = useMemo(
    () => new Set(translateChannels),
    [translateChannels],
  );
  const addableTranslateChannels = pluginTranslateOptions.filter(
    (option) => !selectedChannelSet.has(option.channel),
  );
  const channelLabel = (channel: string): string =>
    pluginTranslateOptions.find((option) => option.channel === channel)?.label ??
    t("ai_settings.translate_channel_unavailable");
  const setTranslateChannels = (next: string[]) => {
    if (!settings) return;
    setSettings({
      ...settings,
      translateChannels: next,
      translateChannel: next[0] ?? "",
    } as AISettingsType);
    setSuccessMessage(null);
    setTestResult(null);
  };
  const addTranslateChannel = (channel: string) => {
    if (translateChannels.includes(channel)) return;
    setTranslateChannels([...translateChannels, channel]);
  };
  const removeTranslateChannel = (channel: string) => {
    setTranslateChannels(translateChannels.filter((item) => item !== channel));
  };

  // ---------- 提供商编辑（行内展开，不再用弹窗） ----------

  const isDraftDirty = () =>
    draft !== null &&
    draftBaseline !== null &&
    draftSnapshot(draft) !== draftBaseline;

  const scrollToEditor = () => {
    if (typeof window === "undefined") return;
    window.requestAnimationFrame?.(() => {
      const panel = providerEditorRef.current;
      panel?.scrollIntoView?.({
        block: "nearest",
        behavior: "smooth",
      });
      // 行内展开后把焦点交给编辑区（tabIndex=-1），键盘/读屏不会停在原地
      panel?.focus?.({ preventScroll: true });
    });
  };

  // 删除确认条出现时聚焦「取消」；Esc 仅取消确认条，不能穿透把整个设置弹窗关掉
  useEffect(() => {
    if (!pendingDeleteProvider) return;
    deleteCancelRef.current?.focus();
    const targetId = pendingDeleteProvider.id;
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key !== "Escape") return;
      event.preventDefault();
      // 捕获阶段拦下：先于 HeroUI Modal 的全局 Esc 监听，避免连设置一起关闭
      event.stopImmediatePropagation();
      setPendingDeleteProvider(null);
      window.requestAnimationFrame?.(() => {
        document
          .querySelector<HTMLButtonElement>(
            `[data-testid="provider-delete-${targetId}"]`,
          )
          ?.focus();
      });
    };
    window.addEventListener("keydown", onKeyDown, true);
    return () => window.removeEventListener("keydown", onKeyDown, true);
  }, [pendingDeleteProvider]);

  /** 正在编辑且草稿有改动时，不允许直接切到别的提供商/新建，避免无提示丢改动 */
  const ensureDraftReplaceable = () => {
    if (!isDraftDirty()) return true;
    setError(t("ai_settings.draft_unsaved_switch_hint"));
    scrollToEditor();
    return false;
  };

  const openDraft = (entry: AIProviderConfig) => {
    const next = draftOf(entry);
    setDraft(next);
    setDraftBaseline(draftSnapshot(next));
    setProviderStep("connection");
    setRequestOptionsOpen(Boolean(next.requestOptionsText.trim()));
    setProbeChoices(null);
    setProbeError(null);
    setNewModelInput("");
    setTestResult(null);
    setSuccessMessage(null);
    setError(null);
    scrollToEditor();
  };

  const handleSelectProvider = (id: string) => {
    // 再点当前正在编辑的行：没改动就收起，有改动保持展开
    if (draft?.id === id) {
      if (!isDraftDirty()) handleCancelDraft();
      return;
    }
    if (!ensureDraftReplaceable()) return;
    const entry = providers.find((item) => item.id === id);
    if (!entry) return;
    openDraft(entry);
  };

  const handleStartCreate = () => {
    if (draft?.id === null) {
      scrollToEditor();
      return;
    }
    if (!ensureDraftReplaceable()) return;
    const next = emptyDraft(t("ai_settings.new_provider"));
    setDraft(next);
    setDraftBaseline(draftSnapshot(next));
    setProviderStep("connection");
    setRequestOptionsOpen(false);
    setProbeChoices(null);
    setProbeError(null);
    setNewModelInput("");
    setTestResult(null);
    setSuccessMessage(null);
    setError(null);
    scrollToEditor();
  };

  const handleCancelDraft = () => {
    const cancelledId = draft?.id;
    setDraft(null);
    setDraftBaseline(null);
    setProviderStep("connection");
    setProbeChoices(null);
    setProbeError(null);
    setNewModelInput("");
    setTestResult(null);
    setError(null);
    // 收起编辑区后把焦点还给触发行：编辑 → 对应「编辑」按钮；新建 → 顶部「添加」
    if (typeof window !== "undefined") {
      window.requestAnimationFrame?.(() => {
        const selector =
          cancelledId === null
            ? '[data-testid="provider-add-button"]'
            : cancelledId
              ? `[data-testid="provider-edit-${cancelledId}"]`
              : null;
        if (selector) {
          document.querySelector<HTMLButtonElement>(selector)?.focus();
        }
      });
    }
  };

  const patchDraft = (patch: Partial<ProviderDraft>) => {
    setDraft((prev) => (prev ? { ...prev, ...patch } : prev));
    setSuccessMessage(null);
    setTestResult(null);
    setError(null);
  };

  /** 切换协议：选 TypeSafe 时预填打分模型与默认地址，省得手敲。 */
  const handleProviderTypeChange = (value: AIProvider) => {
    if (!draft || value === draft.provider) return;
    if (value === "typesafe") {
      patchDraft({
        provider: "typesafe",
        models:
          draft.models.length > 0 ? draft.models : ["jev-latest", "jev-1.14.0"],
        model: draft.model || "jev-latest",
        baseUrl: draft.baseUrl || "https://api.typesafe.ai",
      });
    } else {
      patchDraft({ provider: value });
    }
    setProbeChoices(null);
    setProbeError(null);
  };

  const addModel = (model: string) => {
    if (!draft) return;
    const value = model.trim();
    if (!value || draft.models.includes(value)) return;
    patchDraft({
      models: [...draft.models, value],
      model: draft.model || value,
    });
  };

  const removeModel = (model: string) => {
    if (!draft) return;
    const models = draft.models.filter((m) => m !== model);
    patchDraft({
      models,
      model: draft.model === model ? (models[0] ?? "") : draft.model,
    });
  };

  const toggleProbeModel = (model: string) => {
    if (!draft) return;
    if (draft.models.includes(model)) {
      removeModel(model);
    } else {
      addModel(model);
    }
  };

  const addModelFromInput = () => {
    if (!newModelInput.trim()) return;
    addModel(newModelInput);
    setNewModelInput("");
    setProbeError(null);
  };

  const handleProbeModels = async () => {
    if (!draft) return;
    setIsProbing(true);
    setProbeChoices(null);
    setProbeError(null);
    try {
      const result = await listAIModels({
        provider: draft.provider,
        apiKey: draft.apiKey,
        baseUrl: draft.baseUrl,
      });
      setProbeChoices(result.models);
    } catch (err) {
      setProbeError(
        err instanceof Error ? err.message : t("ai_settings.probe_failed"),
      );
    } finally {
      setIsProbing(false);
    }
  };

  /**
   * 把一份提供商列表落库：平铺字段始终同步成「当前使用」那份（后端 AI 请求读的就是它）。
   * 成功返回 saved，失败抛错前已把 error 写好。
   */
  const persistProviders = async (
    list: AIProviderConfig[],
    activeId: string,
    options?: { preserveError?: boolean },
  ): Promise<AISettingsType | null> => {
    if (!settings) return null;
    const clean = list.filter((item) => !item.placeholder);
    const active = clean.find((item) => item.id === activeId) ?? null;
    const payload: AISettingsType = {
      ...settings,
      provider: active ? active.provider : settings.provider,
      apiKey: active ? active.apiKey : "",
      baseUrl: active ? active.baseUrl : "",
      model: active ? active.model : "",
      requestOptions: active ? (active.requestOptions ?? {}) : {},
      providers: clean,
      activeProviderId: active ? active.id : undefined,
    };
    setIsSaving(true);
    // 关闭设置时草稿校验失败但行为区仍要落库：保留草稿的行内报错，别被这次保存清掉
    if (!options?.preserveError) setError(null);
    try {
      const saved = await updateAISettings(payload);
      queryClient.setQueryData(["aiSettings"], saved);
      setSettings(saved);
      setProviders(
        saved.providers && saved.providers.length > 0
          ? saved.providers
          : clean,
      );
      setActiveProviderId(saved.activeProviderId || "");
      behaviorBaselineRef.current = behaviorSnapshotOf(saved);
      return saved;
    } catch (err) {
      if (err instanceof ApiError) {
        setError(err.message);
      } else {
        setError(t("ai_settings.failed_to_save"));
      }
      return null;
    } finally {
      setIsSaving(false);
    }
  };

  /**
   * 保存当前行内草稿；成功时返回落库后的提供商列表与当前使用 id，
   * 供 flushPending 在「草稿 + 行为区同时有改动」时接着保存行为区，
   * 避免用旧闭包里的 realProviders 把刚保存的提供商覆盖掉。
   */
  const handleSaveDraft = async (): Promise<{
    providers: AIProviderConfig[];
    activeId: string;
  } | null> => {
    if (!draft) return null;
    const ro = parseRequestOptions(draft.requestOptionsText);
    if (!ro.ok) {
      setError(t("ai_settings.request_options_invalid"));
      setAiSubTab("models");
      scrollToEditor();
      return null;
    }
    const isNew = draft.id === null;
    const id = draft.id ?? `provider-${Date.now()}`;
    const models = normalizeModels(draft.model, draft.models);
    // 没有模型时不能落库：否则新提供商被设为「当前使用」后 model 为空，
    // 会被当成不可用并清空当前提供商（外部模型配置全部失效）。
    if (models.length === 0 || !models[0]?.trim()) {
      setError(t("ai_settings.model_required"));
      setProviderStep("models");
      // 关闭设置点「保存并离开」时若停在行为子标签，切回模型页让行内错误可见
      setAiSubTab("models");
      scrollToEditor();
      return null;
    }
    const entry: AIProviderConfig = {
      id,
      name: draft.name.trim() || draft.provider,
      provider: draft.provider,
      baseUrl: draft.baseUrl.trim(),
      model: models[0] ?? "",
      models,
      apiKey: draft.apiKey,
      requestOptions: ro.value,
    };
    const list = isNew
      ? [...realProviders, entry]
      : realProviders.map((item) => (item.id === id ? entry : item));
    // 新增提供商时：typesafe 不能作为「当前使用」（它只做质量打分，不支持翻译/摘要/自动化），
    // 故新增 typesafe 卡片后保持原 activeProviderId 不变，需用户手动在质量打分场景里选它。
    const nextActive = nextActiveAfterProviderSave(
      isNew,
      draft.provider,
      id,
      activeProviderId,
    );
    const saved = await persistProviders(list, nextActive);
    if (!saved) return null;
    setSuccessMessage(t("ai_settings.settings_saved"));
    setDraft(null);
    setDraftBaseline(null);
    setProviderStep("connection");
    setProbeChoices(null);
    setProbeError(null);
    setNewModelInput("");
    return { providers: list, activeId: nextActive };
  };

  const closeDeleteConfirm = (restoreId: string | null, focusAdd = false) => {
    setPendingDeleteProvider(null);
    if (typeof window === "undefined") return;
    window.requestAnimationFrame?.(() => {
      const selector = focusAdd
        ? '[data-testid="provider-add-button"]'
        : restoreId
          ? `[data-testid="provider-delete-${restoreId}"]`
          : null;
      if (selector) {
        document.querySelector<HTMLButtonElement>(selector)?.focus();
      }
    });
  };

  const handleDeleteProvider = async (id: string) => {
    const remaining = realProviders.filter((item) => item.id !== id);
    const nextActive =
      activeProviderId === id
        ? (remaining.find((item) => item.model)?.id ?? "")
        : activeProviderId;
    if (draft?.id === id) {
      setDraft(null);
      setDraftBaseline(null);
    }
    await persistProviders(remaining, nextActive);
    setSuccessMessage(null);
  };

  const handleSetActiveProvider = async (id: string) => {
    // typesafe 只能作质量打分 / 推荐阅读判定场景的来源，不能作「当前使用」，这里再兜底拦一次
    const target = realProviders.find((item) => item.id === id);
    if (target?.provider === "typesafe") return;
    const saved = await persistProviders(realProviders, id);
    if (!saved) return;
    setSuccessMessage(t("ai_settings.settings_saved"));
    showToast(t("ai_settings.active_provider_changed"));
  };

  const handleTestDraft = async () => {
    if (!draft) return;
    const ro = parseRequestOptions(draft.requestOptionsText);
    if (!ro.ok) return;
    setIsTesting(true);
    setTestResult(null);
    try {
      const result = await testAIConnection({
        provider: draft.provider,
        apiKey: draft.apiKey,
        baseUrl: draft.baseUrl,
        model: draft.model,
        requestOptions: ro.value,
      });
      setTestResult(result);
    } catch (err) {
      setTestResult({
        success: false,
        error: err instanceof Error ? err.message : "Test failed",
      });
    } finally {
      setIsTesting(false);
    }
  };

  const buildSettingsPayload = (activeIdOverride?: string): AISettingsType | null => {
    if (!settings) return null;
    const activeId = activeIdOverride ?? activeProviderId;
    const active =
      realProviders.find((item) => item.id === activeId) ?? null;
    return {
      ...settings,
      provider: active ? active.provider : settings.provider,
      apiKey: active ? active.apiKey : "",
      baseUrl: active ? active.baseUrl : "",
      model: active ? active.model : "",
      requestOptions: active ? (active.requestOptions ?? {}) : {},
      providers: realProviders,
      activeProviderId: active ? active.id : undefined,
    };
  };

  // 未保存改动 = 提供商草稿差异 + 行为区尚未落库的改动（防抖窗口内或保存失败时都要拦一下）
  const providerDirty =
    draft !== null &&
    draftBaseline !== null &&
    draftSnapshot(draft) !== draftBaseline;
  const behaviorSnapshot = settings ? behaviorSnapshotOf(settings) : null;
  const behaviorDirty =
    settings !== null &&
    behaviorBaselineRef.current !== null &&
    behaviorSnapshot !== null &&
    behaviorSnapshot !== behaviorBaselineRef.current;
  const flushPending = async (): Promise<boolean> => {
    // 只有草稿真的有改动才保存；只是展开了行内编辑区（草稿 pristine，甚至还没模型）
    // 不应该在关闭设置时被强行保存/报错，更不能吃掉行为区待落库的改动。
    let providersForFlush = realProviders;
    let activeForFlush = activeProviderId;
    if (draft && providerDirty) {
      const savedDraft = await handleSaveDraft();
      if (!savedDraft) {
        // 草稿此刻不合法（如新提供商没模型 / 请求参数 JSON 填错）保存失败时：
        // 行为区的改动仍然合法，先单独落库；同时返回 false，让设置弹窗留在原地，
        // 不关闭窗口、不丢弃用户已填写的草稿。
        if (behaviorDirty) {
          await persistProviders(realProviders, activeProviderId, {
            preserveError: true,
          });
        }
        return false;
      }
      providersForFlush = savedDraft.providers;
      activeForFlush = savedDraft.activeId;
    }
    if (behaviorDirty) {
      const saved = await persistProviders(providersForFlush, activeForFlush);
      return saved !== null;
    }
    return true;
  };
  useSettingsDirty(
    "ai",
    providerDirty || behaviorDirty,
    t("settings.dirty_label_ai"),
    () => flushPending(),
  );

  useEffect(() => {
    providerDirtyRef.current = providerDirty;
  }, [providerDirty]);

  // ---------- 行为区自动保存（防抖 ~800ms，行内反馈） ----------
  useEffect(() => {
    if (!settings || !behaviorSnapshot) return;
    const baselineSnapshot = behaviorBaselineRef.current;
    if (
      baselineSnapshot === null ||
      behaviorSnapshot === baselineSnapshot ||
      providerDirtyRef.current
    ) {
      return;
    }
    const timer = setTimeout(async () => {
      const payload = buildSettingsPayload();
      if (!payload) return;
      setAutoSaveState("saving");
      try {
        const saved = await updateAISettings(payload);
        queryClient.setQueryData(["aiSettings"], saved);
        setSettings(saved);
        behaviorBaselineRef.current = behaviorSnapshotOf(saved);
        setAutoSaveState("saved");
        setTimeout(() => {
          setAutoSaveState((state) => (state === "saved" ? "idle" : state));
        }, 1500);
      } catch {
        setAutoSaveState("error");
      }
    }, AUTO_SAVE_DELAY_MS);
    return () => clearTimeout(timer);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [behaviorSnapshot]);

  if (isLoading) {
    return (
      <div className="space-y-5">
        {[0, 1, 2].map((i) => (
          <div
            key={i}
            className="h-28 animate-pulse rounded-2xl border border-border/60 bg-card/30"
          />
        ))}
      </div>
    );
  }

  if (!settings) {
    return (
      <div className="rounded-md bg-destructive/10 px-3 py-2 text-sm text-destructive">
        {error || t("ai_settings.failed_to_load")}
      </div>
    );
  }

  const inputClass =
    "h-9 w-full min-w-0 rounded-md border border-border bg-background px-3 text-sm focus:border-primary focus:outline-none";

  /** 分场景下拉：跟随当前使用 + 每家提供商库里的每个模型。
   *  allowTypeSafe=false 时过滤掉 typesafe —— 翻译/摘要/自动化/推荐画像生成只走 chat 补全，
   *  typesafe 只有 System One 判定接口，只在「质量打分」「推荐 · 阅读判定」场景可选。 */
  const buildSceneOptions = (
    allowTypeSafe: boolean,
    options?: { onlyTypeSafe?: boolean; emptyLabel?: string },
  ): SelectOption[] => [
    { value: "", label: options?.emptyLabel ?? t("ai_settings.scene_follow") },
    ...realProviders
      .filter((item) =>
        options?.onlyTypeSafe
          ? item.provider === "typesafe"
          : allowTypeSafe || item.provider !== "typesafe",
      )
      .flatMap((item) => {
        const models = providerModels(item);
        return models.map((model) => ({
          value: `provider:${item.id}#${model}`,
          label: `${item.name || item.provider} · ${model}`,
        }));
      }),
  ];
  const sceneOptions = buildSceneOptions(false);
  // 翻译：可只用免费翻译通道（不调用 AI 模型，也不做模型兜底）。
  const translateSceneOptions: SelectOption[] = [
    { value: "free", label: t("ai_settings.scene_translate_free") },
    ...sceneOptions,
  ];
  // 摘要：可只用免费（免费翻译 + 本地规则）或只用本地规则，两者都不调用 AI 模型。
  const summarySceneOptions: SelectOption[] = [
    { value: "free", label: t("ai_settings.scene_summary_free") },
    { value: "local", label: t("ai_settings.scene_summary_local") },
    ...sceneOptions,
  ];
  const qualitySceneOptions = buildSceneOptions(true);
  const judgeSceneOptions = buildSceneOptions(true, {
    onlyTypeSafe: true,
    emptyLabel: t("ai_settings.scene_judge_unset"),
  });
  // 语义检索 · 向量化：只接受 openai / compatible（走 /v1/embeddings）；留空 = 不启用。
  const embeddingSceneOptions: SelectOption[] = [
    { value: "", label: t("ai_settings.scene_embedding_unset") },
    ...realProviders
      .filter((item) => item.provider === "openai" || item.provider === "compatible")
      .flatMap((item) => {
        const models = providerModels(item);
        return models.map((model) => ({
          value: `provider:${item.id}#${model}`,
          label: `${item.name || item.provider} · ${model}`,
        }));
      }),
  ];
  /** 某场景当前实际生效的提供商 · 模型（给行内文本提示用） */
  const sceneEffectiveText = (scene: AISceneKey): string =>
    t("ai_settings.scene_effective", {
      value: describeEffectiveAIScene(resolveEffectiveAIScene(settings, scene), t),
    });
  const embeddingEffectiveText = (): string => {
    const effective = resolveEffectiveAIScene(settings, "embedding");
    if (effective.ready || effective.reason !== "unconfigured") {
      return describeEffectiveAIScene(effective, t);
    }
    return t("ai_settings.scene_embedding_unset_hint");
  };
  const sceneValueOptions = (
    current?: string,
    options: SelectOption[] = sceneOptions,
    goneLabel?: string,
  ): SelectOption[] => {
    if (!current) return options;
    if (options.some((option) => option.value === current)) {
      return options;
    }
    // 旧值 provider:<id>（不带模型）/ 免费通道 / 提供商被删：保留原值，标出可读名，别悄悄清空
    let label = current;
    if (current === "free") {
      label = t("ai_settings.scene_free");
    } else if (current.startsWith("provider:")) {
      const [id, model] = current.slice("provider:".length).split("#");
      const found = realProviders.find((item) => item.id === id);
      if (found) {
        label = `${found.name || found.provider} · ${
          model || found.model || t("ai_settings.scene_default_model")
        }`;
      } else {
        // 普通场景删卡后按「跟随当前使用」处理；阅读判定删卡反而是不判定，文案分开。
        label = goneLabel ?? t("ai_settings.scene_provider_gone");
      }
    }
    return [{ value: current, label }, ...options];
  };

  const isBaseURLRequiredDraft =
    draft?.provider === "openai" || draft?.provider === "compatible";
  const canSaveDraft =
    draft !== null &&
    draftRequestOptions.ok &&
    !isSaving &&
    draft.models.length > 0 &&
    !!draft.model.trim();
  const canTestDraft =
    draft !== null &&
    !isTesting &&
    !!draft.apiKey.trim() &&
    !!draft.model.trim() &&
    (!isBaseURLRequiredDraft || !!draft.baseUrl.trim()) &&
    draftRequestOptions.ok;

  const currentProviderText = noUsableActive
    ? t("ai_settings.current_provider_none")
    : t("ai_settings.current_provider", {
        name: activeProvider?.name || activeProvider?.provider || "-",
        model: activeProvider?.model || "-",
      });

  // 朗读折叠卡摘要：引擎 · 语音（留空 = 系统默认）· 语速
  const ttsVoiceName =
    listVoices().find((voice) => voice.voiceURI === ttsVoiceURI)?.name ||
    t("settings.tts_voice_default");
  const ttsSummary = [
    t(ttsEngine === "cloud" ? "settings.tts_engine_cloud" : "settings.tts_engine_browser"),
    ttsVoiceName,
    `${ttsRate}×`,
  ].join(" · ");

  /** 提供商表单：新建与编辑共用同一套两步行内编辑区（连接信息 → 模型）。 */
  const renderProviderEditor = () => {
    if (!draft) return null;
    const isNew = draft.id === null;
    const step = providerStep;
    const baseUrlInvalid =
      (draft.provider === "openai" || draft.provider === "compatible") &&
      !draft.baseUrl.trim();
    const canEnterModels = !baseUrlInvalid;
    const goToModels = () => {
      if (!canEnterModels) return;
      setProviderStep("models");
    };
    const saveLabel =
      isNew && canBeActiveProvider(draft.provider)
        ? t("ai_settings.save_and_activate")
        : t("ai_settings.save");
    const apiKeyPlaceholder =
      draft.provider === "openai"
        ? "sk-..."
        : draft.provider === "anthropic"
          ? "sk-ant-..."
          : t("ai_settings.enter_api_key");
    const baseUrlPlaceholder =
      draft.provider === "compatible"
        ? "https://openrouter.ai/api/v1"
        : draft.provider === "openai"
          ? "https://api.openai.com/v1"
          : draft.provider === "typesafe"
            ? "https://api.typesafe.ai"
            : t("ai_settings.leave_empty_for_default");
    const labelClass = "text-xs font-medium text-foreground";
    const editorId = `provider-editor-${draft.id ?? "new"}`;
    const editorTitleId = `${editorId}-title`;

    return (
      <div
        ref={providerEditorRef}
        id={editorId}
        role="region"
        aria-labelledby={editorTitleId}
        tabIndex={-1}
        data-testid="provider-editor-panel"
        data-step={step}
        className={cn(
          "bg-secondary/25 px-4 py-4 outline-none",
          isNew ? "border-b border-border/50" : "border-t border-border/50",
        )}
      >
        <div className="flex items-start justify-between gap-3">
          <div className="flex min-w-0 items-start gap-2.5">
            <span
              className="mt-0.5 flex size-8 shrink-0 items-center justify-center rounded-[10px] bg-primary/10 text-primary"
              aria-hidden
            >
              {isNew ? (
                <Plus className="size-4" />
              ) : (
                <Pencil className="size-3.5" />
              )}
            </span>
            <div className="min-w-0">
              <h3
                id={editorTitleId}
                className="text-sm font-semibold text-foreground"
              >
                {isNew
                  ? t("ai_settings.add_provider_title")
                  : t("ai_settings.edit_provider_title")}
              </h3>
              <p className="mt-0.5 text-xs leading-relaxed text-muted-foreground">
                {t("ai_settings.provider_modal_desc")}
              </p>
            </div>
          </div>
          <Button
            isIconOnly
            size="sm"
            variant="ghost"
            aria-label={t("ai_settings.collapse_editor")}
            className="-mr-1 -mt-1 size-8 min-w-8 shrink-0 text-muted-foreground hover:text-foreground"
            onPress={handleCancelDraft}
          >
            <X className="size-4" aria-hidden />
          </Button>
        </div>

        <div className="mt-4 space-y-4">
                {/* 两步指示：连接信息 → 模型；第一步完成后可随时回看修改 */}
                <ol
                  className="flex items-center gap-2"
                  aria-label={t("ai_settings.provider_steps_label")}
                >
                  <li className="shrink-0">
                    <button
                      type="button"
                      onClick={() => setProviderStep("connection")}
                      aria-current={step === "connection" ? "step" : undefined}
                      data-testid="provider-step-connection"
                      className="flex items-center gap-2 rounded-md text-xs outline-none focus-visible:ring-2 focus-visible:ring-primary/40"
                    >
                      <span
                        className={cn(
                          "flex size-5 items-center justify-center rounded-full text-[11px] font-medium tabular-nums transition-colors",
                          step === "connection"
                            ? "bg-primary text-primary-foreground"
                            : "bg-primary/10 text-primary",
                        )}
                      >
                        {step === "models" ? (
                          <Check className="size-3" aria-hidden />
                        ) : (
                          "1"
                        )}
                      </span>
                      <span
                        className={cn(
                          step === "connection"
                            ? "font-medium text-foreground"
                            : "text-muted-foreground",
                        )}
                      >
                        {t("ai_settings.step_connection")}
                      </span>
                    </button>
                  </li>
                  <li aria-hidden className="h-px w-4 bg-border/70 sm:w-8" />
                  <li className="shrink-0">
                    <button
                      type="button"
                      disabled={!canEnterModels}
                      onClick={goToModels}
                      aria-current={step === "models" ? "step" : undefined}
                      data-testid="provider-step-models"
                      className="flex items-center gap-2 rounded-md text-xs outline-none transition-opacity focus-visible:ring-2 focus-visible:ring-primary/40 disabled:cursor-not-allowed disabled:opacity-50"
                    >
                      <span
                        className={cn(
                          "flex size-5 items-center justify-center rounded-full text-[11px] font-medium tabular-nums transition-colors",
                          step === "models"
                            ? "bg-primary text-primary-foreground"
                            : "border border-border/70 text-muted-foreground",
                        )}
                      >
                        2
                      </span>
                      <span
                        className={cn(
                          step === "models"
                            ? "font-medium text-foreground"
                            : "text-muted-foreground",
                        )}
                      >
                        {t("ai_settings.step_models")}
                      </span>
                    </button>
                  </li>
                </ol>

                {error && (
                  <p
                    role="alert"
                    className="rounded-lg bg-destructive/10 px-3 py-2 text-xs leading-relaxed text-destructive"
                  >
                    {error}
                  </p>
                )}

                {step === "connection" ? (
                  <div className="space-y-4">
                    {/* 协议选择：卡片式单选，名称 + 一句用途说明 */}
                    <div className="space-y-2">
                      <span className={labelClass}>
                        {t("ai_settings.protocol")}
                      </span>
                      <ToggleButtonGroup
                        aria-label={t("ai_settings.protocol")}
                        selectionMode="single"
                        disallowEmptySelection
                        isDetached
                        selectedKeys={new Set([draft.provider])}
                        onSelectionChange={(keys) => {
                          const first = [...keys].map(String)[0] as
                            | AIProvider
                            | undefined;
                          if (first) handleProviderTypeChange(first);
                        }}
                        className="grid w-full grid-cols-1 gap-2 sm:grid-cols-2"
                      >
                        {PROVIDERS.map((item) => (
                          <ToggleButton
                            key={item.value}
                            id={item.value}
                            variant="ghost"
                            className="h-auto min-h-[54px] w-full flex-col items-start justify-center gap-0.5 rounded-xl border border-border/60 bg-card px-3 py-2 text-left data-[selected=true]:border-primary/50 data-[selected=true]:bg-primary/5"
                          >
                            <span className="text-[13px] font-medium leading-5">
                              {item.label}
                            </span>
                            <span className="text-[11px] font-normal leading-snug whitespace-normal text-muted-foreground">
                              {t(`ai_settings.provider_${item.value}_desc`)}
                            </span>
                          </ToggleButton>
                        ))}
                      </ToggleButtonGroup>
                    </div>

                    <div className="grid gap-4 sm:grid-cols-2">
                      <div className="space-y-1.5">
                        <label htmlFor="provider-name" className={labelClass}>
                          {t("ai_settings.provider_name")}
                        </label>
                        <Input
                          id="provider-name"
                          value={draft.name}
                          onChange={(event) =>
                            patchDraft({ name: event.target.value })
                          }
                          placeholder={t(
                            "ai_settings.provider_name_placeholder",
                          )}
                          className="h-9 w-full"
                        />
                      </div>
                      <div className="space-y-1.5">
                        <label
                          htmlFor="provider-api-key"
                          className={labelClass}
                        >
                          {t("ai_settings.api_key")}
                        </label>
                        <Input
                          id="provider-api-key"
                          type="password"
                          value={draft.apiKey}
                          onChange={(event) =>
                            patchDraft({ apiKey: event.target.value })
                          }
                          placeholder={apiKeyPlaceholder}
                          className="h-9 w-full"
                        />
                      </div>
                    </div>

                    <div className="space-y-1.5">
                      <label
                        htmlFor="provider-base-url"
                        className={cn(labelClass, "flex items-center gap-1")}
                      >
                        <span>{t("ai_settings.base_url")}</span>
                        {baseUrlInvalid && (
                          <span aria-hidden className="text-destructive">
                            {t("ai_settings.required")}
                          </span>
                        )}
                        {!baseUrlInvalid && draft.provider === "anthropic" && (
                          <span className="text-[11px] font-normal text-muted-foreground">
                            {t("ai_settings.optional")}
                          </span>
                        )}
                      </label>
                      <Input
                        id="provider-base-url"
                        value={draft.baseUrl}
                        onChange={(event) =>
                          patchDraft({ baseUrl: event.target.value })
                        }
                        placeholder={baseUrlPlaceholder}
                        className="h-9 w-full font-mono text-xs"
                      />
                      {isLoopbackBaseUrl(draft.baseUrl) && (
                        <p className="text-[11px] leading-relaxed text-muted-foreground">
                          {t("ai_settings.loopback_hint")}
                        </p>
                      )}
                    </div>
                  </div>
                ) : (
                  <div className="space-y-4">
                    {/* 模型库 */}
                    <div className="space-y-2.5">
                      <div className="flex flex-wrap items-start justify-between gap-2">
                        <div className="min-w-0 flex-1">
                          <h3 className="text-sm font-medium text-foreground">
                            {t("ai_settings.models_library")}
                          </h3>
                          <p className="mt-0.5 text-xs leading-relaxed text-muted-foreground">
                            {t("ai_settings.models_library_hint")}
                          </p>
                        </div>
                        <Button
                          size="sm"
                          variant="outline"
                          className="shrink-0"
                          isDisabled={isProbing || baseUrlInvalid}
                          onPress={() => void handleProbeModels()}
                        >
                          {isProbing ? (
                            <Spinner size="sm" />
                          ) : (
                            <Radar className="size-3.5" />
                          )}
                          {isProbing
                            ? t("ai_settings.probing")
                            : t("ai_settings.probe_models")}
                        </Button>
                      </div>

                      {draft.models.length === 0 ? (
                        <p className="rounded-xl border border-border/60 bg-secondary/20 px-3 py-5 text-center text-xs text-muted-foreground">
                          {t("ai_settings.models_library_empty")}
                        </p>
                      ) : (
                        <RadioGroup
                          aria-label={t("ai_settings.default_model")}
                          value={draft.model}
                          onChange={(value: string) =>
                            patchDraft({ model: value })
                          }
                          className="overflow-hidden rounded-xl border border-border/60 bg-card"
                        >
                          {draft.models.map((model) => (
                            <div
                              key={model}
                              data-testid={`provider-model-${model}`}
                              className="flex items-center gap-2 border-b border-border/50 px-3 py-1.5 last:border-b-0"
                            >
                              <Radio value={model} className="min-w-0 flex-1">
                                <Radio.Content className="min-w-0 gap-2">
                                  <Radio.Control>
                                    <Radio.Indicator />
                                  </Radio.Control>
                                  <span className="truncate text-[13px] text-foreground">
                                    {model}
                                  </span>
                                </Radio.Content>
                              </Radio>
                              {model === draft.model && (
                                <span
                                  data-slot="default-model-badge"
                                  className="shrink-0 rounded-full bg-primary/10 px-1.5 py-0.5 text-[10px] font-medium leading-4 text-primary"
                                >
                                  {t("ai_settings.default_model_badge")}
                                </span>
                              )}
                              <Button
                                isIconOnly
                                size="sm"
                                variant="ghost"
                                aria-label={`${t("ai_settings.remove_model")} ${model}`}
                                className="size-7 min-w-7 shrink-0 text-muted-foreground hover:bg-destructive/10 hover:text-destructive"
                                onPress={() => removeModel(model)}
                              >
                                <X className="size-3.5" aria-hidden />
                              </Button>
                            </div>
                          ))}
                        </RadioGroup>
                      )}
                    </div>

                    {probeError && (
                      <p
                        role="alert"
                        className="rounded-lg bg-destructive/10 px-3 py-2 text-xs leading-relaxed text-destructive"
                      >
                        {probeError}
                      </p>
                    )}

                    {probeChoices && probeChoices.length > 0 && (
                      <div className="space-y-1.5 rounded-xl border border-border/60 bg-secondary/20 p-1.5">
                        <div className="flex items-center justify-between gap-2 px-1.5 pt-0.5">
                          <span className="text-xs text-muted-foreground">
                            {t("ai_settings.probe_result", {
                              count: probeChoices.length,
                            })}
                          </span>
                          <button
                            type="button"
                            onClick={() => {
                              const merged = normalizeModels(draft.model, [
                                ...draft.models,
                                ...probeChoices,
                              ]);
                              patchDraft({
                                models: merged,
                                model: draft.model || merged[0] || "",
                              });
                            }}
                            className="text-xs font-medium text-primary transition-colors hover:underline"
                          >
                            {t("ai_settings.probe_add_all")}
                          </button>
                        </div>
                        <div className="max-h-44 overflow-y-auto rounded-lg bg-background p-1">
                          {probeChoices.map((model) => {
                            const picked = draft.models.includes(model);
                            return (
                              <button
                                key={model}
                                type="button"
                                onClick={() => toggleProbeModel(model)}
                                data-testid={`probe-model-${model}`}
                                aria-pressed={picked}
                                className="flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-left text-xs transition-colors hover:bg-secondary/60"
                              >
                                <span
                                  className={cn(
                                    "flex size-4 shrink-0 items-center justify-center rounded border transition-colors",
                                    picked
                                      ? "border-primary bg-primary text-primary-foreground"
                                      : "border-border bg-card",
                                  )}
                                >
                                  {picked && (
                                    <Check className="size-3" aria-hidden />
                                  )}
                                </span>
                                <span className="min-w-0 truncate">{model}</span>
                              </button>
                            );
                          })}
                        </div>
                      </div>
                    )}

                    {/* 手动补充一个探测不到的模型名 */}
                    <div className="flex items-center gap-2">
                      <Input
                        value={newModelInput}
                        onChange={(event) =>
                          setNewModelInput(event.target.value)
                        }
                        onKeyDown={(event) => {
                          if (event.key === "Enter") {
                            event.preventDefault();
                            addModelFromInput();
                          }
                        }}
                        aria-label={t("ai_settings.add_model")}
                        placeholder={t("ai_settings.model_example", {
                          example:
                            draft.provider === "typesafe"
                              ? "jev-latest"
                              : "deepseek-chat",
                        })}
                        className="h-9 min-w-0 flex-1"
                      />
                      <Button
                        size="sm"
                        variant="outline"
                        className="shrink-0"
                        isDisabled={!newModelInput.trim()}
                        onPress={addModelFromInput}
                      >
                        <Plus className="size-3.5" />
                        {t("ai_settings.add_model")}
                      </Button>
                    </div>

                    {/* 请求参数：高级选项，默认收起，避免长 JSON 抢焦点 */}
                    <div className="rounded-xl border border-border/60 bg-secondary/20 px-3 py-2.5">
                      <button
                        type="button"
                        aria-expanded={requestOptionsOpen}
                        onClick={() =>
                          setRequestOptionsOpen((open) => !open)
                        }
                        className="flex w-full items-center gap-2 text-left outline-none focus-visible:ring-2 focus-visible:ring-primary/40 rounded-md"
                      >
                        <span className="min-w-0 flex-1">
                          <span className="block text-xs font-medium text-foreground">
                            {t("ai_settings.request_options")}
                          </span>
                          <span className="mt-0.5 block text-[11px] leading-relaxed text-muted-foreground">
                            {t("ai_settings.request_options_hint")}
                          </span>
                        </span>
                        <ChevronDown
                          className={cn(
                            "size-4 shrink-0 text-muted-foreground transition-transform",
                            requestOptionsOpen && "rotate-180",
                          )}
                          aria-hidden
                        />
                      </button>
                      {requestOptionsOpen && (
                        <div className="mt-2.5 space-y-1.5">
                          <textarea
                            aria-label={t("ai_settings.request_options")}
                            value={draft.requestOptionsText}
                            onChange={(event) =>
                              patchDraft({
                                requestOptionsText: event.target.value,
                              })
                            }
                            placeholder={JSON.stringify(
                              { key: "value" },
                              null,
                              2,
                            )}
                            className={cn(
                              "min-h-24 w-full rounded-field border bg-background px-3 py-2 font-mono text-xs focus:border-primary focus:outline-none",
                              draftRequestOptionsError
                                ? "border-destructive"
                                : "border-border",
                            )}
                            spellCheck={false}
                          />
                          {draftRequestOptionsError && (
                            <p className="text-xs text-destructive">
                              {draftRequestOptionsError}
                            </p>
                          )}
                        </div>
                      )}
                    </div>
                  </div>
                )}
        </div>

        <div className="mt-4 flex flex-col gap-2 border-t border-border/50 pt-3 sm:flex-row sm:items-center">
                <div className="flex min-w-0 flex-1 flex-wrap items-center gap-2">
                  {step === "models" && (
                    <Button
                      size="sm"
                      variant="outline"
                      isDisabled={!canTestDraft}
                      onPress={() => void handleTestDraft()}
                    >
                      {isTesting ? (
                        <Spinner size="sm" />
                      ) : (
                        <Radar className="size-3.5" aria-hidden />
                      )}
                      {isTesting
                        ? t("ai_settings.testing")
                        : t("ai_settings.test")}
                    </Button>
                  )}
                  {testResult && (
                    <span
                      role="status"
                      className={cn(
                        "text-xs break-all",
                        testResult.success
                          ? "text-green-600 dark:text-green-400"
                          : "text-destructive",
                      )}
                    >
                      {testResult.success
                        ? t("ai_settings.test_success")
                        : testResult.error}
                    </span>
                  )}
                </div>
                <div className="flex shrink-0 flex-wrap items-center justify-end gap-2">
                  {step === "models" && (
                    <Button
                      size="sm"
                      variant="ghost"
                      onPress={() => setProviderStep("connection")}
                    >
                      {t("ai_settings.provider_modal_back")}
                    </Button>
                  )}
                  <Button
                    size="sm"
                    variant="ghost"
                    onPress={handleCancelDraft}
                  >
                    {t("actions.cancel")}
                  </Button>
                  {step === "connection" ? (
                    <Button
                      size="sm"
                      variant="primary"
                      isDisabled={!canEnterModels}
                      onPress={goToModels}
                    >
                      {t("ai_settings.provider_modal_next")}
                    </Button>
                  ) : (
                    <Button
                      size="sm"
                      variant="primary"
                      isDisabled={!canSaveDraft}
                      onPress={() => void handleSaveDraft()}
                    >
                      {isSaving ? (
                        <>
                          <Spinner size="sm" />
                          {t("ai_settings.saving")}
                        </>
                      ) : (
                        saveLabel
                      )}
                    </Button>
                  )}
                </div>
        </div>
      </div>
    );
  };

  return (
    <SettingsSubTabsLayout
      tabsTestId="ai-subtabs"
      bodyTestId="ai-subtabs-body"
      bodyClassName="space-y-4"
      bodyRef={aiBodyRef}
      tabs={
        <SegmentedControl
          fullWidth
          value={aiSubTab}
          onValueChange={(value) => {
            setAiSubTab(value);
            // 换子标签回到顶部，避免停在上一个子页的滚动位置。
            if (aiBodyRef.current) aiBodyRef.current.scrollTop = 0;
          }}
          options={[
            { value: "models", label: t("ai_settings.tab_models") },
            { value: "behavior", label: t("ai_settings.tab_behavior") },
          ]}
        />
      }
    >
      {aiSubTab === "models" ? (
        <>
      {/* 提供商（连接）：一个提供商可挂多个模型；添加/编辑在卡片里行内展开，不弹窗 */}
      <SectionCard
        icon={<Sparkles className="size-4" />}
        title={t("ai_settings.providers")}
        description={currentProviderText}
        descriptionMode="inline"
        action={
          <Button
            size="sm"
            variant="primary"
            data-testid="provider-add-button"
            aria-expanded={draft?.id === null}
            aria-controls={
              draft?.id === null ? "provider-editor-new" : undefined
            }
            onPress={handleStartCreate}
          >
            <Plus className="size-3.5" />
            {t("ai_settings.add_provider")}
          </Button>
        }
      >
        {realProviders.length === 0 && !draft ? (
          <div
            data-testid="providers-empty"
            className="flex flex-col items-center gap-2 px-4 py-8 text-center"
          >
            <span className="flex size-10 items-center justify-center rounded-xl bg-secondary/60 text-muted-foreground">
              <Sparkles className="size-4" aria-hidden />
            </span>
            <p className="text-sm font-medium text-foreground">
              {t("ai_settings.providers_empty_title")}
            </p>
            <p className="max-w-sm text-xs leading-relaxed text-muted-foreground">
              {t("ai_settings.providers_empty_hint")}
            </p>
            <Button
              size="sm"
              variant="primary"
              className="mt-1"
              onPress={handleStartCreate}
            >
              <Plus className="size-3.5" />
              {t("ai_settings.providers_empty_cta")}
            </Button>
          </div>
        ) : (
          <div
            className="-mx-3 -my-1.5"
            data-testid="provider-list"
          >
            {draft?.id === null && renderProviderEditor()}
            {realProviders.map((item) => {
              const isActive = item.id === activeProviderId;
              const isEditing = draft?.id === item.id;
              const models = providerModels(item);
              const rowEditorId = `provider-editor-${item.id}`;
              // 名字就是协议名（后端合成 / 用户没改名）时用本地化协议名，别显示两遍
              const protocolLabel = t(`ai_settings.provider_${item.provider}`);
              const displayName =
                item.name && item.name !== item.provider
                  ? item.name
                  : protocolLabel;
              const host = providerHost(item.baseUrl);
              const subtitleParts = [
                item.model || t("ai_settings.provider_no_model"),
                t("ai_settings.model_count", { count: models.length }),
              ];
              if (host) subtitleParts.push(host);
              return (
                <div
                  key={item.id}
                  className="border-b border-border/50 last:border-b-0"
                >
                  <div
                    data-testid={`provider-item-${item.id}`}
                    data-active={isActive ? "true" : "false"}
                    data-editing={isEditing ? "true" : "false"}
                    className={cn(
                      "flex flex-col gap-2.5 px-4 py-3 sm:flex-row sm:items-center sm:gap-3",
                      isEditing
                        ? "bg-default/30"
                        : isActive && "bg-primary/[0.025]",
                    )}
                  >
                    <button
                      type="button"
                      aria-expanded={isEditing}
                      aria-controls={isEditing ? rowEditorId : undefined}
                      onClick={() => handleSelectProvider(item.id)}
                      className="flex min-w-0 flex-1 items-center gap-3 rounded-lg text-left outline-none focus-visible:ring-2 focus-visible:ring-primary/40"
                    >
                      <span
                        data-slot="provider-avatar"
                        className={cn(
                          "flex size-9 shrink-0 items-center justify-center rounded-[10px] text-sm font-semibold",
                          isActive
                            ? "bg-primary text-primary-foreground"
                            : "border border-border/60 bg-secondary/50 text-muted-foreground",
                        )}
                        aria-hidden
                      >
                        {providerGlyph(displayName)}
                      </span>
                      <span className="min-w-0 flex-1">
                        <span className="flex flex-wrap items-center gap-x-2 gap-y-1">
                          <span className="truncate text-sm font-medium text-foreground">
                            {displayName}
                          </span>
                          {displayName !== protocolLabel && (
                            <span className="shrink-0 rounded-full border border-border px-1.5 py-px text-[10px] leading-4 text-muted-foreground">
                              {protocolLabel}
                            </span>
                          )}
                          {isActive && (
                            <span
                              data-slot="provider-active-badge"
                              className="inline-flex shrink-0 items-center gap-1 rounded-full bg-primary/10 px-2 py-0.5 text-[10px] font-medium leading-4 text-primary"
                            >
                              <Check className="size-3" aria-hidden />
                              {t("ai_settings.active_badge")}
                            </span>
                          )}
                        </span>
                        <span className="mt-0.5 flex flex-wrap items-center gap-x-1.5 text-xs leading-relaxed text-muted-foreground tabular-nums">
                          {subtitleParts.map((part, index) => (
                            <span
                              key={`${item.id}-sub-${index}`}
                              className="inline-flex min-w-0 max-w-full items-center gap-1.5"
                            >
                              {index > 0 && (
                                <span
                                  aria-hidden
                                  className="text-muted-foreground/40"
                                >
                                  ·
                                </span>
                              )}
                              <span
                                className={cn(
                                  index === 2 && "truncate",
                                  index === 0 && "font-medium text-foreground/80",
                                )}
                              >
                                {part}
                              </span>
                            </span>
                          ))}
                        </span>
                      </span>
                    </button>
                    <div className="flex shrink-0 flex-wrap items-center gap-1.5 pl-12 sm:pl-0">
                      {!isActive && canBeActiveProvider(item.provider) && (
                        <Button
                          size="sm"
                          variant="secondary"
                          className="h-8"
                          onPress={() => void handleSetActiveProvider(item.id)}
                        >
                          {t("ai_settings.set_active")}
                        </Button>
                      )}
                      <Button
                        size="sm"
                        variant={isEditing ? "secondary" : "ghost"}
                        data-testid={`provider-edit-${item.id}`}
                        aria-expanded={isEditing}
                        aria-controls={isEditing ? rowEditorId : undefined}
                        className="h-8 gap-1.5 px-2.5"
                        onPress={() => handleSelectProvider(item.id)}
                      >
                        <Pencil className="size-3.5" aria-hidden />
                        {t("actions.edit")}
                      </Button>
                      <Tooltip>
                        <TooltipTrigger>
                          <Button
                            isIconOnly
                            size="sm"
                            variant="ghost"
                            aria-label={t("ai_settings.delete_provider")}
                            data-testid={`provider-delete-${item.id}`}
                            className="size-8 min-w-8 text-muted-foreground hover:bg-destructive/10 hover:text-destructive"
                            onPress={() =>
                              setPendingDeleteProvider({
                                id: item.id,
                                name: displayName,
                              })
                            }
                          >
                            <Trash2 className="size-3.5" aria-hidden />
                          </Button>
                        </TooltipTrigger>
                        <TooltipContent>
                          {t("ai_settings.delete_provider")}
                        </TooltipContent>
                      </Tooltip>
                    </div>
                  </div>

                  {/* 编辑区：紧贴当前提供商行下方展开 */}
                  {isEditing && renderProviderEditor()}

                  {/* 删除确认：同样行内展开，不弹 AlertDialog */}
                  {pendingDeleteProvider?.id === item.id && (
                    <div
                      data-testid={`provider-delete-confirm-${item.id}`}
                      role="group"
                      aria-labelledby={`provider-delete-title-${item.id}`}
                      aria-live="polite"
                      className="border-t border-border/50 bg-destructive/[0.04] px-4 py-3"
                    >
                      <div className="flex flex-col gap-2.5 sm:flex-row sm:items-center sm:justify-between sm:gap-3">
                        <div className="min-w-0">
                          <p
                            id={`provider-delete-title-${item.id}`}
                            className="text-xs font-medium text-foreground"
                          >
                            {t("ai_settings.delete_provider_title")}
                          </p>
                          <p className="mt-0.5 text-xs leading-relaxed text-muted-foreground">
                            {t("ai_settings.delete_provider_desc", {
                              name: displayName,
                            })}
                          </p>
                          {isActive && (
                            <p className="mt-1 text-xs leading-relaxed text-muted-foreground">
                              {t("ai_settings.delete_provider_active_hint")}
                            </p>
                          )}
                        </div>
                        <div className="flex shrink-0 items-center justify-end gap-2">
                          <Button
                            ref={deleteCancelRef}
                            size="sm"
                            variant="ghost"
                            className="h-8"
                            onPress={() => closeDeleteConfirm(item.id)}
                          >
                            {t("actions.cancel")}
                          </Button>
                          <Button
                            size="sm"
                            variant="danger"
                            className="h-8"
                            isDisabled={isSaving}
                            onPress={() => {
                              const target = pendingDeleteProvider;
                              closeDeleteConfirm(null, true);
                              if (target) void handleDeleteProvider(target.id);
                            }}
                          >
                            {t("ai_settings.delete_provider")}
                          </Button>
                        </div>
                      </div>
                    </div>
                  )}
                </div>
              );
            })}
          </div>
        )}
      </SectionCard>

      {/* 分场景模型：翻译 / 摘要 / 自动化 / 质量打分 / 推荐画像生成 / 推荐阅读判定各可用不同提供商的某个模型 */}
      <div ref={sceneSectionRef} data-testid="scene-section">
        <SectionCard
          icon={<Layers className="size-4" />}
          title={t("ai_settings.scene_section")}
          description={t("ai_settings.scene_hint")}
        >
          <div className="divide-y divide-border/50">
            <SettingRow
              label={t("ai_settings.scene_translate")}
              hint={sceneEffectiveText("translate")}
              hintMode="inline"
            >
              <Select
                ariaLabel={t("ai_settings.scene_translate")}
                value={settings.sceneTranslate ?? ""}
                placeholder={t("ai_settings.scene_follow")}
                onChange={(value) => handleChange("sceneTranslate", value)}
                options={sceneValueOptions(
                  settings.sceneTranslate,
                  translateSceneOptions,
                )}
                className="w-64 shrink-0"
              />
            </SettingRow>
            <SettingRow
              label={t("ai_settings.scene_summary")}
              hint={sceneEffectiveText("summary")}
              hintMode="inline"
            >
              <Select
                ariaLabel={t("ai_settings.scene_summary")}
                value={settings.sceneSummary ?? ""}
                placeholder={t("ai_settings.scene_follow")}
                onChange={(value) => handleChange("sceneSummary", value)}
                options={sceneValueOptions(
                  settings.sceneSummary,
                  summarySceneOptions,
                )}
                className="w-64 shrink-0"
              />
            </SettingRow>
            <SettingRow
              label={t("ai_settings.scene_automation")}
              hint={sceneEffectiveText("automation")}
              hintMode="inline"
              disabled={!hasUsableModel}
            >
              <Select
                ariaLabel={t("ai_settings.scene_automation")}
                value={settings.sceneAutomation ?? ""}
                placeholder={t("ai_settings.scene_follow")}
                onChange={(value) => handleChange("sceneAutomation", value)}
                options={sceneValueOptions(settings.sceneAutomation)}
                disabled={!hasUsableModel}
                className="w-64 shrink-0"
              />
            </SettingRow>
            <SettingRow
              label={t("ai_settings.scene_quality")}
              hint={sceneEffectiveText("quality")}
              hintMode="inline"
              info={t("ai_settings.scene_quality_hint")}
            >
              <Select
                ariaLabel={t("ai_settings.scene_quality")}
                value={settings.sceneQuality ?? ""}
                placeholder={t("ai_settings.scene_follow")}
                onChange={(value) => handleChange("sceneQuality", value)}
                options={sceneValueOptions(
                  settings.sceneQuality,
                  qualitySceneOptions,
                )}
                className="w-64 shrink-0"
              />
            </SettingRow>
            <SettingRow
              label={t("ai_settings.scene_recommend_profile")}
              hint={sceneEffectiveText("recommendProfile")}
              hintMode="inline"
            >
              <Select
                ariaLabel={t("ai_settings.scene_recommend_profile")}
                value={settings.sceneRecommendProfile ?? ""}
                placeholder={t("ai_settings.scene_follow")}
                onChange={(value) =>
                  handleChange("sceneRecommendProfile", value)
                }
                options={sceneValueOptions(settings.sceneRecommendProfile)}
                className="w-64 shrink-0"
              />
            </SettingRow>
            <SettingRow
              label={t("ai_settings.scene_recommend_judge")}
              hint={sceneEffectiveText("recommendJudge")}
              hintMode="inline"
            >
              <Select
                ariaLabel={t("ai_settings.scene_recommend_judge")}
                value={settings.sceneRecommendJudge ?? ""}
                placeholder={t("ai_settings.scene_judge_unset")}
                onChange={(value) =>
                  handleChange("sceneRecommendJudge", value)
                }
                options={sceneValueOptions(
                  settings.sceneRecommendJudge,
                  judgeSceneOptions,
                  t("ai_settings.scene_provider_gone_judge"),
                )}
                className="w-64 shrink-0"
              />
            </SettingRow>
            <SettingRow
              label={t("ai_settings.scene_embedding")}
              hint={embeddingEffectiveText()}
              hintMode="inline"
              info={t("ai_settings.scene_embedding_hint")}
            >
              <Select
                ariaLabel={t("ai_settings.scene_embedding")}
                value={settings.sceneEmbedding ?? ""}
                placeholder={t("ai_settings.scene_embedding_unset")}
                onChange={(value) => handleChange("sceneEmbedding", value)}
                options={sceneValueOptions(
                  settings.sceneEmbedding,
                  embeddingSceneOptions,
                )}
                className="w-64 shrink-0"
              />
            </SettingRow>
          </div>
        </SectionCard>
        <EmbeddingSettingsSection settings={settings} onChange={handleChange} />
      </div>

      {/* 消息 */}
      {error && (
        <div className="rounded-md bg-destructive/10 px-3 py-2 text-sm text-destructive">
          {error}
        </div>
      )}
      {successMessage && (
        <div className="rounded-md bg-green-500/10 px-3 py-2 text-sm text-green-600 dark:bg-green-500/20 dark:text-green-400">
          {successMessage}
        </div>
      )}

      {/* MCP 服务：连接管理 + 「新建 MCP 订阅」向导入口 */}
      <MCPServersSection />

      {/* K0 · F1：设置页「AI」分区挂点；没有贡献时不渲染 */}
      <AreaMount
        area="settings.ai"
        variant="settings"
        selection={{}}
        wrapperClassName="space-y-3"
      />
        </>
      ) : (
        <>
      {/* AI 行为（这一块自动保存） */}
      <SectionCard
        icon={<SlidersHorizontal className="size-4" />}
        title={t("ai_settings.behavior_section")}
        action={
          <span
            className={cn(
              "text-xs",
              autoSaveState === "error" && "text-destructive",
              autoSaveState === "saved" && "text-green-600 dark:text-green-400",
              autoSaveState === "idle" && "text-muted-foreground",
            )}
          >
            {autoSaveState === "saving" && t("ai_settings.autosave_saving")}
            {autoSaveState === "saved" && t("ai_settings.autosave_saved")}
            {autoSaveState === "error" && t("ai_settings.autosave_failed")}
          </span>
        }
      >
        <div>
          <GroupLabel>{t("ai_settings.behavior_group_summary")}</GroupLabel>
          <div className="divide-y divide-border/50">
            <SettingRow
              label={t("ai_settings.summary_language")}
              hint={t("ai_settings.summary_language_hint")}
            >
              <Select
                ariaLabel={t("ai_settings.summary_language")}
                value={settings.summaryLanguage}
                onChange={(value) => handleChange("summaryLanguage", value)}
                options={SUMMARY_LANGUAGE_OPTIONS}
                className="w-40 shrink-0"
              />
            </SettingRow>

            <SettingRow
              label={t("ai_settings.auto_summary")}
              hint={t("ai_settings.auto_summary_hint")}
            >
              <Switch
                checked={settings.autoSummary}
                onCheckedChange={(checked) =>
                  handleChange("autoSummary", checked)
                }
                className="shrink-0"
              />
            </SettingRow>

            <SettingRow
              label={t("ai_settings.entry_brief")}
              hint={t("ai_settings.entry_brief_hint")}
            >
              <Switch
                checked={settings.entryBriefEnabled !== false}
                onCheckedChange={(checked) =>
                  handleChange("entryBriefEnabled", checked)
                }
                className="shrink-0"
              />
            </SettingRow>
          </div>
        </div>

        <div>
          <GroupLabel>{t("ai_settings.behavior_group_translate")}</GroupLabel>
          <div className="divide-y divide-border/50">
            {/* 翻译通道：免 key 通道按顺序轮询 */}
            <div className="px-1 py-2.5">
              <div className="min-w-0">
                <span className="text-sm font-medium">
                  {t("ai_settings.translate_channel")}
                  <InfoHint
                    className="-ml-0.5 align-middle"
                    text={
                      translateFreeOnly
                        ? t("ai_settings.translate_channel_hint_free")
                        : t("ai_settings.translate_channel_hint")
                    }
                  />
                </span>
              </div>
              <div className="mt-2 space-y-1.5">
                {translateChannels.length === 0 ? (
                  <p className="rounded-[var(--radius)] border border-dashed border-border/60 px-3 py-2 text-xs text-muted-foreground">
                    {pluginTranslateOptions.length === 0
                      ? t("ai_settings.translate_channels_no_provider")
                      : translateFreeOnly
                        ? t("ai_settings.translate_channels_empty_free")
                        : t("ai_settings.translate_channels_empty")}
                  </p>
                ) : (
                  <Reorder.Group
                    axis="y"
                    values={translateChannels}
                    onReorder={setTranslateChannels}
                    className="list-none space-y-1.5 p-0"
                  >
                    {translateChannels.map((channel, index) => (
                      <Reorder.Item
                        key={channel}
                        value={channel}
                        drag="y"
                        dragElastic={0}
                        dragTransition={{ bounceStiffness: 600, bounceDamping: 50 }}
                        transition={{ duration: 0.15 }}
                        whileDrag={{ zIndex: 10 }}
                        className={`relative flex cursor-grab select-none items-center gap-2 rounded-[var(--radius)] border border-border/60 bg-card/40 px-2.5 py-1.5 active:cursor-grabbing ${
                          availableChannelSet.has(channel) ? "" : "border-dashed opacity-65"
                        }`}
                      >
                        <GripVertical
                          className="size-4 shrink-0 text-muted-foreground/70"
                          aria-hidden="true"
                        />
                        <span className="flex size-5 shrink-0 items-center justify-center rounded-full bg-primary/10 text-[11px] font-medium text-primary">
                          {index + 1}
                        </span>
                        <span className="min-w-0 flex-1 truncate text-sm">
                          {channelLabel(channel)}
                        </span>
                        <button
                          type="button"
                          onPointerDown={(event) => event.stopPropagation()}
                          onClick={() => removeTranslateChannel(channel)}
                          title={t("ai_settings.translate_channel_remove")}
                          className="shrink-0 cursor-pointer text-muted-foreground transition-colors duration-200 hover:text-destructive"
                        >
                          <X className="size-3.5" />
                        </button>
                      </Reorder.Item>
                    ))}
                  </Reorder.Group>
                )}
                {addableTranslateChannels.length > 0 && (
                  <div className="flex flex-wrap items-center gap-1.5 pt-0.5">
                    {addableTranslateChannels.map((option) => (
                      <button
                        key={option.channel}
                        type="button"
                        onClick={() => addTranslateChannel(option.channel)}
                        className="flex items-center gap-1 rounded-[var(--radius)] border border-border px-2.5 py-1 text-xs text-foreground transition-colors duration-200 hover:bg-item-hover"
                      >
                        <Plus className="size-3.5" /> {option.label}
                      </button>
                    ))}
                  </div>
                )}
              </div>
            </div>

            <SettingRow
              label={t("ai_settings.auto_translate")}
              hint={t("ai_settings.auto_translate_hint")}
            >
              <Switch
                checked={settings.autoTranslate}
                onCheckedChange={(checked) =>
                  handleChange("autoTranslate", checked)
                }
                className="shrink-0"
              />
            </SettingRow>

            <SettingRow
              label={t("ai_settings.translation_display_mode")}
              hint={t("ai_settings.translation_display_mode_hint")}
            >
              <SegmentedControl
                className="shrink-0"
                value={settings.translationDisplayMode ?? "translated"}
                onValueChange={(value) =>
                  handleChange(
                    "translationDisplayMode",
                    value === "bilingual" ? "bilingual" : "translated",
                  )
                }
                options={[
                  {
                    value: "translated",
                    label: t("ai_settings.translation_display_translated"),
                  },
                  {
                    value: "bilingual",
                    label: t("ai_settings.translation_display_bilingual"),
                  },
                ]}
              />
            </SettingRow>
          </div>
        </div>
      </SectionCard>

      {/* 高级选项：模型与网络 / 质量与调用限制，默认收起 */}
      <SettingsCollapsible
        title={t("ai_settings.behavior_advanced")}
        summary={t("ai_settings.behavior_advanced_summary")}
        count={t("ai_settings.item_count", { count: 3 })}
        expanded={advancedOpen}
        onToggle={() => setAdvancedOpen((open) => !open)}
        bodyId="ai-advanced-body"
        testId="ai-advanced-collapsible"
      >
        <SettingRow
          label={t("ai_settings.fallback_to_model")}
          hint={
            translateFreeOnly
              ? t("ai_settings.fallback_to_model_hint_free")
              : t("ai_settings.fallback_to_model_hint")
          }
          disabled={translateFreeOnly}
        >
          <Switch
            className="shrink-0"
            checked={settings.fallbackToModel !== false}
            disabled={translateFreeOnly}
            onCheckedChange={(checked) =>
              handleChange("fallbackToModel", checked)
            }
          />
        </SettingRow>

        <SettingRow
          label={t("ai_settings.ai_use_proxy")}
          hint={t("ai_settings.ai_use_proxy_hint")}
        >
          <Switch
            className="shrink-0"
            checked={settings.useProxy === true}
            onCheckedChange={(checked) =>
              handleChange("useProxy", checked)
            }
          />
        </SettingRow>

        <SettingRow
          label={t("ai_settings.rate_limit_label")}
          hint={t("ai_settings.rate_limit_hint")}
        >
          <input
            type="number"
            value={settings.rateLimit}
            onChange={(e) =>
              handleChange("rateLimit", parseInt(e.target.value) || 10)
            }
            min={1}
            max={100}
            className={cn(inputClass, "w-20 shrink-0")}
          />
        </SettingRow>
      </SettingsCollapsible>

      {/* 文本朗读：引擎 / 语音 / 语速，默认收起 */}
      <SettingsCollapsible
        title={t("settings.tts_title")}
        summary={ttsSummary}
        count={t("ai_settings.item_count", { count: 3 })}
        expanded={speechOpen}
        onToggle={() => setSpeechOpen((open) => !open)}
        bodyId="ai-speech-body"
        testId="ai-speech-collapsible"
      >
        <SpeechSettings />
      </SettingsCollapsible>

        </>
      )}
    </SettingsSubTabsLayout>
  );
}
