import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import {
  AlertCircle,
  Captions,
  ChevronDown,
  ChevronUp,
  Cloud,
  HardDrive,
  Languages,
  LocateFixed,
  Play,
  RefreshCw,
  Rss,
  Settings,
  SlidersHorizontal,
  Sparkles,
  Zap,
} from "lucide-react";
import {
  AlertDialog,
  Button,
  Chip,
  Input,
  Popover,
  ProgressBar,
  Spinner,
  ToggleButtonGroup,
  ToggleButton,
} from "@heroui/react";
import { cn } from "@/lib/utils";
import { Select, type SelectOption } from "@/components/ui/select";
import { InfoHint } from "@/components/settings/settings-primitives";
import {
  cancelPodcastTranscript,
  cancelPodcastTranscriptTranslation,
  fetchPodcastTranscript,
  generatePodcastTranscript,
  getPodcastTranscript,
  getPodcastTranscriptOptions,
  selectPodcastTranscriptSource,
  translatePodcastTranscript,
} from "@/api";
import type {
  Entry,
  Feed,
  PodcastTranscriptGenerationRequest,
  PodcastTranscriptJob,
  PodcastTranscriptOptions,
  PodcastTranscriptSegment,
  PodcastTranscriptStatus,
  PodcastTranscriptTranslation,
} from "@/types/api";
import {
  usePodcastPlayerStore,
} from "@/stores/podcast-player-store";

interface PodcastTranscriptPanelProps {
  entry: Entry;
  feed?: Feed;
  /** 嵌在「简介 / 字幕」切换里时去掉独立分区标题与上下分隔 */
  embedded?: boolean;
}

type TranscriptEngine = "cloud" | "local";

interface TranscriptPrefs {
  engine: TranscriptEngine;
  language: string;
  /** 跟随 AI 服务商时的 provider id（空 = 当前使用中的服务商） */
  providerId: string;
  /** 独立云端识别服务预设：follow / doubao / deepseek / openai / custom ...；空串表示尚未同步过 */
  cloudProvider: string;
  cloudBaseUrl: string;
  cloudModel: string;
  localBinary: string;
  localModel: string;
  /** 字幕翻译目标语言 */
  translationTarget: string;
  /** 当前查看的译文模式（空 = 有精翻优先精翻，否则翻译） */
  translationMode: "" | "fast" | "polished";
  /** 译文显示方式：双语 / 原文 / 译文 */
  translationDisplay: "bilingual" | "original" | "translated";
}

function looksLikeASRModel(model?: string): boolean {
  const lower = (model ?? "").trim().toLowerCase();
  if (!lower) return false;
  return ["whisper", "transcribe", "asr", "sensevoice", "paraformer", "funasr", "audio", "voice"].some(
    (keyword) => lower.includes(keyword),
  );
}

function findActiveTranscriptIndex(
  segments: PodcastTranscriptSegment[],
  currentTime: number,
): number {
  if (segments.length === 0) return -1;
  const liveTime = currentTime + 0.05;
  let lo = 0;
  let hi = segments.length - 1;
  let ans = -1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    const seg = segments[mid];
    if (seg && seg.start <= liveTime) {
      ans = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return ans;
}

const PREFS_STORAGE_KEY = "krss.podcast.transcriptPrefs";
const POLL_INTERVAL_MS = 1000;
const TRANSCRIPT_LANGUAGES = [
  "auto",
  "zh",
  "en",
  "ja",
  "ko",
  "es",
  "fr",
  "de",
  "pt",
  "ru",
] as const;

const DEFAULT_PREFS: TranscriptPrefs = {
  engine: "cloud",
  language: "auto",
  providerId: "",
  cloudProvider: "",
  cloudBaseUrl: "",
  cloudModel: "",
  localBinary: "",
  localModel: "",
  translationTarget: "zh-CN",
  translationMode: "",
  translationDisplay: "bilingual",
};

const STEP_KEYS: Record<string, string> = {
  download: "podcast.transcript_step_feed_download",
  parse: "podcast.transcript_step_feed_parse",
  save: "podcast.transcript_step_feed_save",
  download_audio: "podcast.transcript_step_download_audio",
  prepare_audio: "podcast.transcript_step_prepare_audio",
  transcribe: "podcast.transcript_step_transcribe",
  postprocess: "podcast.transcript_step_postprocess",
  prepare_context: "podcast.transcript_translate_step_prepare",
  translate: "podcast.transcript_translate_step_translate",
  polish: "podcast.transcript_translate_step_polish",
};

const TRANSLATION_TARGETS = [
  "zh-CN",
  "zh-TW",
  "en",
  "ja",
  "ko",
] as const;


function readPrefs(): TranscriptPrefs {
  try {
    const raw = localStorage.getItem(PREFS_STORAGE_KEY);
    if (!raw) return DEFAULT_PREFS;
    const parsed = JSON.parse(raw) as Partial<TranscriptPrefs> | null;
    if (!parsed || typeof parsed !== "object") return DEFAULT_PREFS;
    return {
      engine: parsed.engine === "local" ? "local" : "cloud",
      language:
        typeof parsed.language === "string" && parsed.language
          ? parsed.language
          : DEFAULT_PREFS.language,
      providerId:
        typeof parsed.providerId === "string" ? parsed.providerId : "",
      cloudProvider:
        typeof parsed.cloudProvider === "string" ? parsed.cloudProvider : "",
      cloudBaseUrl:
        typeof parsed.cloudBaseUrl === "string" ? parsed.cloudBaseUrl : "",
      cloudModel:
        typeof parsed.cloudModel === "string" ? parsed.cloudModel : "",
      localBinary:
        typeof parsed.localBinary === "string" ? parsed.localBinary : "",
      localModel:
        typeof parsed.localModel === "string" ? parsed.localModel : "",
      translationTarget:
        typeof parsed.translationTarget === "string" && parsed.translationTarget
          ? parsed.translationTarget
          : DEFAULT_PREFS.translationTarget,
      translationMode:
        parsed.translationMode === "fast" || parsed.translationMode === "polished"
          ? parsed.translationMode
          : "",
      translationDisplay:
        parsed.translationDisplay === "original" ||
        parsed.translationDisplay === "translated"
          ? parsed.translationDisplay
          : "bilingual",
    };
  } catch {
    return DEFAULT_PREFS;
  }
}

function writePrefs(prefs: TranscriptPrefs): void {
  try {
    localStorage.setItem(PREFS_STORAGE_KEY, JSON.stringify(prefs));
  } catch {
    // 忽略持久化失败
  }
}

function normalizePrefsWithOptions(
  prefs: TranscriptPrefs,
  options: PodcastTranscriptOptions,
): TranscriptPrefs {
  let next = prefs;
  if (next.providerId && !options.providers.some((item) => item.id === next.providerId)) {
    next = { ...next, providerId: "" };
  }
  const presets = options.presets ?? [];
  if (!next.cloudProvider) {
    // 老用户首次打开：优先展示服务端已保存的独立 ASR 配置，否则跟随当前 AI 服务商。
    const saved = options.cloudConfig;
    if (saved?.provider) {
      next = {
        ...next,
        cloudProvider: saved.provider,
        cloudBaseUrl: saved.baseUrl || "",
        cloudModel: saved.model || "",
        providerId: "",
      };
    } else {
      next = { ...next, cloudProvider: "follow" };
    }
  } else if (
    presets.length > 0 &&
    next.cloudProvider !== "follow" &&
    !presets.some((item) => item.id === next.cloudProvider)
  ) {
    next = { ...next, cloudProvider: "follow" };
  }
  return next;
}

/** 字幕时间码：m:ss，超过一小时才显示 h:mm:ss */
function formatTranscriptTime(seconds: number): string {
  const total = Math.max(
    0,
    Math.floor(Number.isFinite(seconds) ? seconds : 0),
  );
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const secs = total % 60;
  if (hours > 0) {
    return `${hours}:${String(minutes).padStart(2, "0")}:${String(secs).padStart(2, "0")}`;
  }
  return `${minutes}:${String(secs).padStart(2, "0")}`;
}

function errorMessage(error: unknown): string {
  if (error instanceof Error && error.message.trim()) return error.message;
  return String(error);
}

/**
 * 播客单集字幕面板（issue #13）：
 * - 优先展示 RSS `<podcast:transcript>` 拉取并清洗后的字幕；
 * - 没有来源字幕时可切云端（OpenAI 兼容 /audio/transcriptions）或本机 whisper.cpp 生成；
 * - 每句带时间码，当前播放句高亮并自动跟随滚动，点句可直接从该句开始播放；
 * - 面板本身的设置保存在 localStorage，生成进度/结果由后端按集缓存，重开页面可继续查看。
 */
export function PodcastTranscriptPanel({
  entry,
  feed,
  embedded = false,
}: PodcastTranscriptPanelProps) {
  const { t } = useTranslation();
  const entryId = entry.id;
  const entryIdRef = useRef(entryId);
  entryIdRef.current = entryId;

  const [status, setStatus] = useState<PodcastTranscriptStatus | null>(null);
  const [loading, setLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const [actionError, setActionError] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const [cancelling, setCancelling] = useState(false);
  const [switchingSource, setSwitchingSource] = useState<string | null>(null);
  const [options, setOptions] = useState<PodcastTranscriptOptions | null>(null);
  const [optionsError, setOptionsError] = useState<string | null>(null);
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [translationOpen, setTranslationOpen] = useState(false);
  const [cancellingTranslation, setCancellingTranslation] = useState(false);
  const [cancelTranslationDialogOpen, setCancelTranslationDialogOpen] = useState(false);
  const [selectedSourceUrl, setSelectedSourceUrl] = useState("");
  const [prefs, setPrefs] = useState<TranscriptPrefs>(readPrefs);
  const [cloudApiKey, setCloudApiKey] = useState("");
  const [collapsed, setCollapsed] = useState(false);
  const [followPlayback, setFollowPlayback] = useState(true);

  const requestSeqRef = useRef(0);
  const autoFetchRef = useRef<string | null>(null);
  const listRef = useRef<HTMLDivElement | null>(null);
  const cueRefs = useRef<Record<number, HTMLButtonElement | null>>({});
  const prefsRef = useRef(prefs);
  prefsRef.current = prefs;

  const updatePrefs = useCallback((patch: Partial<TranscriptPrefs>) => {
    setPrefs((prev) => {
      const next = { ...prev, ...patch };
      writePrefs(next);
      return next;
    });
  }, []);

  const loadStatus = useCallback(
    async (silent = false) => {
      const targetEntryId = entryId;
      const seq = ++requestSeqRef.current;
      if (!silent) setLoading(true);
      try {
        const next = await getPodcastTranscript(targetEntryId);
        if (entryIdRef.current !== targetEntryId || seq !== requestSeqRef.current) {
          return;
        }
        setStatus(next);
        setLoadError(null);
      } catch (error) {
        if (entryIdRef.current !== targetEntryId || seq !== requestSeqRef.current) {
          return;
        }
        if (!silent) setLoadError(errorMessage(error));
      } finally {
        if (
          entryIdRef.current === targetEntryId &&
          seq === requestSeqRef.current &&
          !silent
        ) {
          setLoading(false);
        }
      }
    },
    [entryId],
  );

  const loadOptions = useCallback(async () => {
    const targetEntryId = entryIdRef.current;
    setOptionsError(null);
    try {
      const next = await getPodcastTranscriptOptions();
      if (entryIdRef.current !== targetEntryId) return;
      setOptions(next);
      setPrefs((prev) => {
        const normalized = normalizePrefsWithOptions(prev, next);
        if (normalized !== prev) writePrefs(normalized);
        return normalized;
      });
    } catch (error) {
      if (entryIdRef.current !== targetEntryId) return;
      setOptionsError(errorMessage(error));
    }
  }, []);

  // 切换单集：清空上一集的状态并加载字幕；配置探测一次即可（打开设置弹层时会再刷新）。
  useEffect(() => {
    requestSeqRef.current += 1;
    autoFetchRef.current = null;
    cueRefs.current = {};
    setStatus(null);
    setLoading(true);
    setLoadError(null);
    setActionError(null);
    setSubmitting(false);
    setCancelling(false);
    setSwitchingSource(null);
    setSettingsOpen(false);
    setTranslationOpen(false);
    setCancellingTranslation(false);
    setCancelTranslationDialogOpen(false);
    setSelectedSourceUrl("");
    setCollapsed(false);
    setFollowPlayback(true);
    void loadStatus();
  }, [entryId, loadStatus]);

  useEffect(() => {
    void loadOptions();
  }, [loadOptions]);

  useEffect(() => {
    if (settingsOpen) void loadOptions();
  }, [settingsOpen, loadOptions]);

  // 有 processing 任务时轮询状态（完成后后端会删掉任务行并带回 transcript / 译文）。
  const processing = status?.job?.status === "processing";
  const translatedProcessing = status?.translationJob?.status === "processing";
  useEffect(() => {
    if (!processing && !translatedProcessing) return;
    const timer = window.setInterval(() => {
      void loadStatus(true);
    }, POLL_INTERVAL_MS);
    return () => window.clearInterval(timer);
  }, [processing, translatedProcessing, loadStatus]);

  const applyJob = useCallback((job: PodcastTranscriptJob) => {
    setStatus((prev) =>
      prev
        ? { ...prev, job }
        : { entryId: job.entryId, transcript: null, variants: [], sources: [], job },
    );
  }, []);

  const handleCancel = useCallback(async () => {
    if (cancelling) return;
    const targetEntryId = entryId;
    setActionError(null);
    setCancelling(true);
    try {
      const next = await cancelPodcastTranscript(targetEntryId);
      if (entryIdRef.current !== targetEntryId) return;
      setStatus(next);
    } catch (error) {
      if (entryIdRef.current !== targetEntryId) return;
      setActionError(errorMessage(error));
      void loadStatus(true);
    } finally {
      if (entryIdRef.current === targetEntryId) setCancelling(false);
    }
  }, [cancelling, entryId, loadStatus]);

  const handleSelectSource = useCallback(
    async (source: "feed" | "generated") => {
      if (switchingSource) return;
      const targetEntryId = entryId;
      setActionError(null);
      setSwitchingSource(source);
      try {
        const next = await selectPodcastTranscriptSource(targetEntryId, source);
        if (entryIdRef.current !== targetEntryId) return;
        setStatus(next);
      } catch (error) {
        if (entryIdRef.current !== targetEntryId) return;
        setActionError(errorMessage(error));
      } finally {
        if (entryIdRef.current === targetEntryId) setSwitchingSource(null);
      }
    },
    [entryId, switchingSource],
  );

  const handleTranslate = useCallback(
    async (mode: "fast" | "polished") => {
      if (submitting || cancellingTranslation || status?.translationJob?.status === "processing") return;
      const targetEntryId = entryId;
      const targetLang = prefsRef.current.translationTarget || "zh-CN";
      setActionError(null);
      setSubmitting(true);
      try {
        const job = await translatePodcastTranscript(targetEntryId, {
          targetLang,
          mode,
        });
        if (entryIdRef.current !== targetEntryId) return;
        updatePrefs({ translationMode: mode });
        setStatus((prev) =>
          prev ? { ...prev, translationJob: job } : prev,
        );
        setTranslationOpen(false);
      } catch (error) {
        if (entryIdRef.current !== targetEntryId) return;
        setActionError(errorMessage(error));
        setTranslationOpen(false);
      } finally {
        if (entryIdRef.current === targetEntryId) setSubmitting(false);
      }
    },
    [cancellingTranslation, entryId, submitting, status?.translationJob?.status, updatePrefs],
  );

  const handleCancelTranslation = useCallback(async (save: boolean) => {
    if (cancellingTranslation) return;
    const targetEntryId = entryId;
    setActionError(null);
    setCancellingTranslation(true);
    try {
      const next = await cancelPodcastTranscriptTranslation(targetEntryId, save);
      if (entryIdRef.current !== targetEntryId) return;
      setStatus(next);
      setCancelTranslationDialogOpen(false);
    } catch (error) {
      if (entryIdRef.current !== targetEntryId) return;
      setActionError(errorMessage(error));
      setCancelTranslationDialogOpen(false);
      void loadStatus(true);
    } finally {
      if (entryIdRef.current === targetEntryId) setCancellingTranslation(false);
    }
  }, [cancellingTranslation, entryId, loadStatus]);

  const handleFetch = useCallback(
    async (automatic = false) => {
      const targetEntryId = entryId;
      setActionError(null);
      setSubmitting(true);
      try {
        const job = selectedSourceUrl
          ? await fetchPodcastTranscript(targetEntryId, selectedSourceUrl)
          : await fetchPodcastTranscript(targetEntryId);
        if (entryIdRef.current !== targetEntryId) return;
        if (!job) {
          // 订阅源没有声明字幕：保持「这期节目没有附带字幕」空态，不显示错误。
          await loadStatus(true);
          return;
        }
        applyJob(job);
      } catch (error) {
        if (entryIdRef.current !== targetEntryId) return;
        setActionError(errorMessage(error));
        if (!automatic) {
          // 自动拉取失败时留着内联错误与「获取字幕」按钮，不反复重试
        }
      } finally {
        if (entryIdRef.current === targetEntryId) setSubmitting(false);
      }
    },
    [entryId, applyJob, selectedSourceUrl, loadStatus],
  );

  // 打开一期没有字幕、没有任务、但 RSS 声明了 <podcast:transcript> 的节目：自动拉一次。
  useEffect(() => {
    if (loading || !status || status.transcript || status.job) return;
    if (status.sources.length === 0) return;
    if (autoFetchRef.current === entryId) return;
    autoFetchRef.current = entryId;
    void handleFetch(true);
  }, [loading, status, entryId, handleFetch]);

  const cloudPresets = useMemo(() => options?.presets ?? [], [options]);
  const selectedCloudPreset = useMemo(
    () => cloudPresets.find((preset) => preset.id === prefs.cloudProvider) ?? null,
    [cloudPresets, prefs.cloudProvider],
  );
  const savedCloudKeyAvailable = Boolean(
    options?.cloudConfig?.hasApiKey &&
      options.cloudConfig.provider === prefs.cloudProvider,
  );
  const cloudAvailable = useMemo(() => {
    if (prefs.cloudProvider === "follow") return Boolean(options?.cloudReady);
    if (!selectedCloudPreset) return false;
    const baseUrl = (prefs.cloudBaseUrl || selectedCloudPreset.baseUrl).trim();
    const model = (prefs.cloudModel || selectedCloudPreset.defaultModel).trim();
    const hasKey = Boolean(cloudApiKey.trim()) || savedCloudKeyAvailable;
    return Boolean(baseUrl && model && (!selectedCloudPreset.needsKey || hasKey));
  }, [cloudApiKey, options, prefs.cloudBaseUrl, prefs.cloudModel, prefs.cloudProvider, savedCloudKeyAvailable, selectedCloudPreset]);
  const localInputsReady = Boolean(
    options?.ffmpegAvailable &&
      (prefs.localBinary.trim() || options?.localBinary) &&
      (prefs.localModel.trim() || options?.localModel),
  );
  const canGenerate =
    Boolean(entry.enclosureUrl) &&
    (prefs.engine === "cloud"
      ? cloudAvailable
      : Boolean(options?.localReady) || localInputsReady);

  type GenerateOverrides = {
    engine?: TranscriptEngine;
    language?: string;
    cloudModel?: string;
  };
  const handleGenerate = useCallback(
    async (overrides?: GenerateOverrides) => {
      if (submitting) return;
      const targetEntryId = entryId;
      const current = prefsRef.current;
      const engine = overrides?.engine ?? current.engine;
      const payload: PodcastTranscriptGenerationRequest = {
        engine,
        language: overrides?.language ?? current.language ?? "auto",
      };
      if (engine === "cloud") {
        const cloudProvider = current.cloudProvider || "follow";
        payload.cloudProvider = cloudProvider;
        const cloudModel =
          overrides?.cloudModel !== undefined
            ? overrides.cloudModel
            : current.cloudModel;
        if (cloudProvider === "follow") {
          if (current.providerId) payload.providerId = current.providerId;
          if (cloudModel.trim()) payload.cloudModel = cloudModel.trim();
        } else {
          const baseUrl = current.cloudBaseUrl.trim();
          if (baseUrl) payload.cloudBaseUrl = baseUrl;
          if (cloudModel.trim()) payload.cloudModel = cloudModel.trim();
          const apiKey = cloudApiKey.trim();
          if (apiKey) payload.cloudApiKey = apiKey;
        }
      } else {
        if (current.localBinary.trim()) {
          payload.localBinary = current.localBinary.trim();
        }
        if (current.localModel.trim()) {
          payload.localModel = current.localModel.trim();
        }
      }
      setActionError(null);
      setSubmitting(true);
      try {
        const job = await generatePodcastTranscript(targetEntryId, payload);
        if (entryIdRef.current !== targetEntryId) return;
        applyJob(job);
        setSettingsOpen(false);
      } catch (error) {
        if (entryIdRef.current !== targetEntryId) return;
        setSettingsOpen(false);
        setActionError(errorMessage(error));
      } finally {
        if (entryIdRef.current === targetEntryId) setSubmitting(false);
      }
    },
    [entryId, applyJob, cloudApiKey, submitting],
  );

  const transcript = status?.transcript ?? null;
  const variants = useMemo(() => status?.variants ?? [], [status]);
  const canSwitchSource =
    variants.some((variant) => variant.source === "feed") &&
    variants.some((variant) => variant.source === "generated");
  const sources = useMemo(() => status?.sources ?? [], [status]);
  const job = status?.job ?? null;
  const segments = useMemo<PodcastTranscriptSegment[]>(
    () => {
      const raw = transcript?.segments ?? [];
      if (raw.length < 2) return raw;
      return [...raw].sort((a, b) =>
        a.start === b.start ? a.end - b.end : a.start - b.start,
      );
    },
    [transcript],
  );

  const playEntryAt = usePodcastPlayerStore((s) => s.playEntryAt);
  // 当前播放句直接由 store selector 算成索引：timeupdate 每 ~250ms 触发一次 selector，
  // 但只有跨句时索引变化才会让面板重渲染，避免上千句列表跟着秒数高频重绘。
  const activeIndex = usePodcastPlayerStore((s) =>
    s.track?.entryId === entryId
      ? findActiveTranscriptIndex(segments, s.currentTime)
      : -1,
  );

  const translations = useMemo<PodcastTranscriptTranslation[]>(
    () => status?.translations ?? [],
    [status],
  );
  const translationJob = status?.translationJob ?? null;
  const translating = translationJob?.status === "processing";
  const targetTranslations = useMemo(
    () =>
      translations.filter(
        (item) => item.targetLang === prefs.translationTarget,
      ),
    [prefs.translationTarget, translations],
  );
  const fastTranslation = useMemo(
    () => targetTranslations.find((item) => item.mode === "fast") ?? null,
    [targetTranslations],
  );
  const polishedTranslation = useMemo(
    () => targetTranslations.find((item) => item.mode === "polished") ?? null,
    [targetTranslations],
  );
  const activeTranslation = useMemo(() => {
    if (prefs.translationMode === "fast") return fastTranslation ?? polishedTranslation;
    if (prefs.translationMode === "polished") return polishedTranslation ?? fastTranslation;
    return polishedTranslation ?? fastTranslation;
  }, [fastTranslation, polishedTranslation, prefs.translationMode]);
  // 翻译任务进行中/失败时，后端带回已译出的逐句快照：匹配当前来源/目标语言/模式时实时显示。
  const liveTranslationJob = useMemo(() => {
    if (!translationJob || !transcript || segments.length === 0) return null;
    if (translationJob.status !== "processing" && translationJob.status !== "failed") return null;
    if (translationJob.source !== transcript.source) return null;
    if (translationJob.targetLang !== prefs.translationTarget) return null;
    if (prefs.translationMode && translationJob.mode !== prefs.translationMode) return null;
    if (activeTranslation && !prefs.translationMode && translationJob.mode !== activeTranslation.mode) return null;
    if (!Array.isArray(translationJob.segments) || translationJob.segments.length !== segments.length) return null;
    return translationJob;
  }, [
    translationJob,
    transcript,
    segments.length,
    prefs.translationTarget,
    prefs.translationMode,
    activeTranslation,
  ]);
  const translationSegments = useMemo(() => {
    if (liveTranslationJob?.segments) return liveTranslationJob.segments;
    if (activeTranslation && activeTranslation.segments.length === segments.length) {
      return activeTranslation.segments;
    }
    return [];
  }, [liveTranslationJob, activeTranslation, segments.length]);
  const activeTranslationMode =
    activeTranslation?.mode ?? liveTranslationJob?.mode ?? null;
  const translationAligned = translationSegments.length === segments.length && translationSegments.length > 0;
  const translationVisible =
    translationAligned && prefs.translationDisplay !== "original";
  const translationBilingual =
    translationAligned && prefs.translationDisplay === "bilingual";

  // 跟随播放：只滚字幕列表自身，不带动整页；尊重减少动效偏好。
  useEffect(() => {
    if (collapsed || !followPlayback || activeIndex < 0) return;
    const container = listRef.current;
    const row = cueRefs.current[activeIndex];
    if (!container || !row) return;
    if (typeof container.scrollTo !== "function") return;
    const targetTop =
      row.offsetTop - container.clientHeight / 2 + row.clientHeight / 2;
    const reduced =
      typeof window !== "undefined" &&
      typeof window.matchMedia === "function" &&
      window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    container.scrollTo({
      top: Math.max(0, targetTop),
      behavior: reduced ? "auto" : "smooth",
    });
  }, [activeIndex, collapsed, followPlayback]);

  const handleCueClick = (seconds: number) => {
    if (!entry.enclosureUrl) return;
    setFollowPlayback(true);
    playEntryAt(entry, feed ?? null, seconds);
  };

  const stepLabel = useCallback(
    (step: string) =>
      t(STEP_KEYS[step] ?? "podcast.transcript_step_unknown"),
    [t],
  );

  const languageLabel = useCallback(
    (code: string) => {
      const normalized = code.trim().toLowerCase();
      if (!normalized) return "";
      if (normalized === "auto") return t("podcast.transcript_lang_auto");
      const base = normalized.split(/[-_]/)[0] ?? normalized;
      const key = `podcast.transcript_lang_${base}`;
      const label = t(key);
      return label === key ? normalized.toUpperCase() : label;
    },
    [t],
  );

  const languageOptions = useMemo<SelectOption[]>(
    () =>
      TRANSCRIPT_LANGUAGES.map((code) => ({
        value: code,
        label: languageLabel(code),
      })),
    [languageLabel],
  );

  const translationLanguageLabel = useCallback(
    (code: string) => {
      switch (code) {
        case "zh-CN":
          return t("podcast.transcript_translate_lang_zh_cn");
        case "zh-TW":
          return t("podcast.transcript_translate_lang_zh_tw");
        case "en":
          return t("podcast.transcript_translate_lang_en");
        case "ja":
          return t("podcast.transcript_translate_lang_ja");
        case "ko":
          return t("podcast.transcript_translate_lang_ko");
        default:
          return code;
      }
    },
    [t],
  );
  const translationTargetOptions = useMemo<SelectOption[]>(
    () =>
      TRANSLATION_TARGETS.map((code) => ({
        value: code,
        label: translationLanguageLabel(code),
      })),
    [translationLanguageLabel],
  );

  const providerOptions = useMemo<SelectOption[]>(
    () => [
      { value: "", label: t("podcast.transcript_provider_follow") },
      ...(options?.providers ?? []).map((provider) => ({
        value: provider.id,
        label: provider.name || provider.id,
      })),
    ],
    [options, t],
  );

  const cloudPresetOptions = useMemo<SelectOption[]>(() => {
    const base: SelectOption[] = [
      { value: "follow", label: t("podcast.transcript_provider_follow") },
      ...cloudPresets.map((preset) => ({
        value: preset.id,
        label: preset.name || preset.id,
      })),
    ];
    if (
      prefs.cloudProvider &&
      prefs.cloudProvider !== "follow" &&
      !cloudPresets.some((preset) => preset.id === prefs.cloudProvider)
    ) {
      base.push({ value: prefs.cloudProvider, label: prefs.cloudProvider });
    }
    return base;
  }, [cloudPresets, prefs.cloudProvider, t]);

  const effectiveDefaultCloudModel = useMemo(() => {
    if (prefs.cloudProvider && prefs.cloudProvider !== "follow") {
      return selectedCloudPreset?.defaultModel || options?.defaultCloudModel || "whisper-1";
    }
    const selected = options?.providers.find((provider) => provider.id === prefs.providerId);
    if (selected && looksLikeASRModel(selected.model)) {
      return selected.model?.trim() || "whisper-1";
    }
    return options?.defaultCloudModel || "whisper-1";
  }, [options, prefs.cloudProvider, prefs.providerId, selectedCloudPreset]);

  const sourceOptions = useMemo<SelectOption[]>(
    () => [
      { value: "", label: t("podcast.transcript_source_auto") },
      ...sources.map((source) => {
        const meta = [source.language, source.type]
          .filter((part): part is string => Boolean(part && part.trim()))
          .join(" · ");
        return {
          value: source.url,
          label: meta ? `${meta} — ${source.url}` : source.url,
        };
      }),
    ],
    [sources, t],
  );

  const sourceLabel = transcript
    ? transcript.source === "feed"
      ? t("podcast.transcript_source_feed")
      : t("podcast.transcript_source_generated")
    : "";

  const metaParts = useMemo(() => {
    if (!transcript) return [];
    const parts: string[] = [];
    if (transcript.format) parts.push(transcript.format.toUpperCase());
    const lang = languageLabel(transcript.language);
    if (lang) parts.push(lang);
    if (transcript.source === "generated") {
      const engine =
        transcript.provider === "whisper.cpp"
          ? transcript.provider
          : transcript.provider || t("podcast.transcript_engine_cloud");
      parts.push(engine);
      if (transcript.model) parts.push(transcript.model);
    }
    if (segments.length > 0) {
      parts.push(t("podcast.transcript_segments_count", { count: segments.length }));
    }
    const translationInfo = activeTranslation ?? (
      translationJob && translationJob.targetLang === prefs.translationTarget
        ? {
            targetLang: translationJob.targetLang,
            mode: translationJob.mode,
            complete: translationJob.status !== "processing",
          }
        : null
    );
    if (translationInfo) {
      const modeLabel =
        translationInfo.mode === "polished"
          ? t("podcast.transcript_translate_mode_polished")
          : t("podcast.transcript_translate_mode_fast");
      parts.push(
        t("podcast.transcript_translated_to", {
          lang: translationLanguageLabel(translationInfo.targetLang),
          mode: modeLabel,
        }),
      );
      if (translating && translationJob?.targetLang === prefs.translationTarget) {
        parts.push(t("podcast.transcript_translate_in_progress"));
      } else if (activeTranslation?.complete === false) {
        parts.push(t("podcast.transcript_translate_incomplete"));
      }
    }
    return parts;
  }, [
    transcript,
    segments.length,
    languageLabel,
    activeTranslation,
    translationJob,
    translating,
    prefs.translationTarget,
    translationLanguageLabel,
    t,
  ]);

  let localStatusText = t("podcast.transcript_local_hint");
  let localStatusWarning = false;
  if (options?.localReady) {
    localStatusText = t("podcast.transcript_local_ready");
  } else if (options && !options.localReady) {
    localStatusWarning = true;
    switch (options.localReason) {
      case "ffmpeg_missing":
        localStatusText = t("podcast.transcript_local_ffmpeg_missing");
        break;
      case "binary_missing":
        localStatusText = t("podcast.transcript_local_binary_missing");
        break;
      case "model_missing":
        localStatusText = t("podcast.transcript_local_model_missing");
        break;
      default:
        localStatusText = t("podcast.transcript_local_hint");
    }
  }

  const renderJob = () => {
    if (!job) return null;
    if (job.status === "processing") {
      const progress = Math.max(0, Math.min(100, job.progress || 0));
      return (
        <div
          className="mt-3 rounded-xl border border-border/60 bg-secondary/40 px-3.5 py-3"
          data-testid="podcast-transcript-progress"
          role="status"
          aria-live="polite"
        >
          <div className="flex items-center justify-between gap-3 text-xs">
            <span className="flex min-w-0 items-center gap-2 font-medium text-foreground">
              <Spinner size="sm" className="shrink-0" />
              <span className="truncate">{stepLabel(job.step)}</span>
            </span>
            <span className="flex shrink-0 items-center gap-1.5">
              <span className="tabular-nums text-muted-foreground">
                {progress}%
              </span>
              <Button
                size="sm"
                variant="ghost"
                className="h-7 rounded-lg px-2 text-xs text-muted-foreground"
                isDisabled={cancelling}
                onPress={() => void handleCancel()}
              >
                {cancelling && <Spinner size="sm" className="size-3" />}
                {t("podcast.transcript_cancel")}
              </Button>
            </span>
          </div>
          <ProgressBar
            value={progress}
            minValue={0}
            maxValue={100}
            aria-label={stepLabel(job.step)}
            className="mt-2 block w-full"
          >
            <ProgressBar.Track className="h-1 bg-foreground/10">
              <ProgressBar.Fill className="rounded-full" />
            </ProgressBar.Track>
          </ProgressBar>
          {job.engine === "local" && (
            <p className="mt-2 text-[11px] leading-relaxed text-muted-foreground">
              {t("podcast.transcript_local_wait")}
            </p>
          )}
        </div>
      );
    }
    if (job.status === "failed") {
      return (
        <div
          className="mt-3 flex items-start gap-2.5 rounded-xl border border-destructive/30 bg-destructive/8 px-3 py-2.5 text-xs text-destructive"
          role="alert"
          data-testid="podcast-transcript-failed"
        >
          <AlertCircle className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
          <div className="min-w-0 flex-1">
            <p className="font-medium">{t("podcast.transcript_job_failed")}</p>
            {job.error && (
              <p className="mt-0.5 break-words leading-relaxed opacity-85">
                {job.error}
              </p>
            )}
          </div>
          <Button
            size="sm"
            variant="ghost"
            className="h-7 shrink-0 rounded-lg px-2 text-xs"
            isDisabled={submitting}
            onPress={() => {
              if (job.engine === "feed") {
                void handleFetch();
              } else {
                void handleGenerate({
                  engine: job.engine === "local" ? "local" : "cloud",
                  language: job.language || prefs.language,
                  cloudModel: job.model || prefs.cloudModel,
                });
              }
            }}
          >
            {t("podcast.retry")}
          </Button>
        </div>
      );
    }
    return null;
  };

  const translationStepLabel = (step: string) =>
    step === "save"
      ? t("podcast.transcript_translate_step_save")
      : stepLabel(step);

  const renderTranslationJob = () => {
    if (!translationJob) return null;
    if (translationJob.status === "processing") {
      const progress = Math.max(0, Math.min(100, translationJob.progress || 0));
      const modeLabel =
        translationJob.mode === "polished"
          ? t("podcast.transcript_translate_mode_polished")
          : t("podcast.transcript_translate_mode_fast");
      return (
        <div
          className="mt-3 rounded-xl border border-border/60 bg-secondary/40 px-3.5 py-3"
          data-testid="podcast-translation-progress"
          role="status"
          aria-live="polite"
        >
          <div className="flex items-center justify-between gap-3 text-xs">
            <span className="flex min-w-0 items-center gap-2 font-medium text-foreground">
              <Spinner size="sm" className="shrink-0" />
              <span className="truncate">
                {modeLabel} · {translationStepLabel(translationJob.step)}
              </span>
            </span>
            <span className="flex shrink-0 items-center gap-1.5">
              <span className="tabular-nums text-muted-foreground">
                {progress}%
              </span>
              <Button
                size="sm"
                variant="ghost"
                className="h-7 rounded-lg px-2 text-xs text-muted-foreground"
                isDisabled={cancellingTranslation}
                onPress={() => setCancelTranslationDialogOpen(true)}
              >
                {cancellingTranslation && <Spinner size="sm" className="size-3" />}
                {t("podcast.transcript_cancel")}
              </Button>
            </span>
          </div>
          <ProgressBar
            value={progress}
            minValue={0}
            maxValue={100}
            aria-label={translationStepLabel(translationJob.step)}
            className="mt-2 block w-full"
          >
            <ProgressBar.Track className="h-1 bg-foreground/10">
              <ProgressBar.Fill className="rounded-full" />
            </ProgressBar.Track>
          </ProgressBar>
        </div>
      );
    }
    if (translationJob.status === "failed") {
      return (
        <div
          className="mt-3 flex items-start gap-2.5 rounded-xl border border-destructive/30 bg-destructive/8 px-3 py-2.5 text-xs text-destructive"
          role="alert"
          data-testid="podcast-translation-failed"
        >
          <AlertCircle className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
          <div className="min-w-0 flex-1">
            <p className="font-medium">{t("podcast.transcript_translate_failed")}</p>
            {translationJob.error && (
              <p className="mt-0.5 break-words leading-relaxed opacity-85">
                {translationJob.error}
              </p>
            )}
          </div>
          <Button
            size="sm"
            variant="ghost"
            className="h-7 shrink-0 rounded-lg px-2 text-xs"
            isDisabled={submitting || translating}
            onPress={() =>
              void handleTranslate(
                translationJob.mode === "polished" ? "polished" : "fast",
              )
            }
          >
            {t("podcast.retry")}
          </Button>
        </div>
      );
    }
    return null;
  };

  const variantControl =
    transcript && canSwitchSource ? (
      <ToggleButtonGroup
        selectionMode="single"
        size="sm"
        aria-label={t("podcast.transcript_variant_switch")}
        className="inline-flex gap-1"
        selectedKeys={[transcript.source]}
        isDisabled={processing || Boolean(switchingSource)}
        onSelectionChange={(keys) => {
          const next = [...keys][0];
          if (
            (next === "feed" || next === "generated") &&
            next !== transcript.source
          ) {
            void handleSelectSource(next);
          }
        }}
      >
        <ToggleButton
          id="feed"
          className="h-7 gap-1 rounded-full px-2 text-[11px] whitespace-nowrap"
        >
          <Rss className="size-3.5 shrink-0" aria-hidden="true" />
          {t("podcast.transcript_source_feed")}
        </ToggleButton>
        <ToggleButton
          id="generated"
          className="h-7 gap-1 rounded-full px-2 text-[11px] whitespace-nowrap"
        >
          <Sparkles className="size-3.5 shrink-0" aria-hidden="true" />
          {t("podcast.transcript_source_generated")}
        </ToggleButton>
      </ToggleButtonGroup>
    ) : transcript ? (
      <Chip
        variant="tertiary"
        className="inline-flex items-center gap-1 text-[11px] whitespace-nowrap"
      >
        {transcript.source === "feed" ? (
          <Rss className="size-3.5 shrink-0" aria-hidden="true" />
        ) : (
          <Sparkles className="size-3.5 shrink-0" aria-hidden="true" />
        )}
        {sourceLabel}
      </Chip>
    ) : null;

  const showEmptyActions =
    Boolean(status) && !loadError && !transcript && !job && !submitting;

  const settingsPanel = (
    <div className="flex flex-col gap-3">
      <div className="flex items-center justify-between gap-2">
        <span className="text-sm font-semibold text-foreground">
          {t("podcast.transcript_settings")}
        </span>
        {optionsError && (
          <span
            className="truncate text-[11px] text-destructive"
            title={optionsError}
          >
            {optionsError}
          </span>
        )}
      </div>

      {sources.length > 1 && (
        <div>
          <span className="mb-1.5 block text-xs font-medium text-muted-foreground">
            {t("podcast.transcript_source")}
          </span>
          <Select
            className="w-full"
            ariaLabel={t("podcast.transcript_source")}
            value={selectedSourceUrl}
            onChange={(value) => setSelectedSourceUrl(value)}
            options={sourceOptions}
          />
        </div>
      )}

      <div>
        <span className="mb-1.5 block text-xs font-medium text-muted-foreground">
          {t("podcast.transcript_engine")}
        </span>
        <ToggleButtonGroup
          selectionMode="single"
          size="sm"
          className="grid w-full grid-cols-2 gap-1.5"
          selectedKeys={[prefs.engine]}
          onSelectionChange={(keys) => {
            const next = [...keys][0];
            if (next === "cloud" || next === "local") {
              updatePrefs({ engine: next });
            }
          }}
        >
          <ToggleButton
            id="cloud"
            aria-label={t("podcast.transcript_engine_cloud")}
            className="h-8 w-full gap-1.5 text-xs"
          >
            <Cloud className="size-3.5" aria-hidden="true" />
            {t("podcast.transcript_engine_cloud")}
          </ToggleButton>
          <ToggleButton
            id="local"
            aria-label={t("podcast.transcript_engine_local")}
            className="h-8 w-full gap-1.5 text-xs"
          >
            <HardDrive className="size-3.5" aria-hidden="true" />
            {t("podcast.transcript_engine_local")}
          </ToggleButton>
        </ToggleButtonGroup>
      </div>

      <div>
        <span className="mb-1.5 block text-xs font-medium text-muted-foreground">
          {t("podcast.transcript_language")}
        </span>
        <Select
          className="w-full"
          ariaLabel={t("podcast.transcript_language")}
          value={prefs.language}
          onChange={(value) => updatePrefs({ language: value })}
          options={languageOptions}
        />
      </div>

      {prefs.engine === "cloud" ? (
        <div className="flex flex-col gap-2.5">
          <div>
            <span className="mb-1.5 block text-xs font-medium text-muted-foreground">
              {t("podcast.transcript_provider_mode")}
            </span>
            <Select
              className="w-full"
              ariaLabel={t("podcast.transcript_provider_mode")}
              value={prefs.cloudProvider || "follow"}
              onChange={(value) => {
                const preset = cloudPresets.find((item) => item.id === value);
                setCloudApiKey("");
                updatePrefs({
                  cloudProvider: value,
                  cloudBaseUrl:
                    value === "follow" ? "" : (preset?.baseUrl ?? ""),
                  cloudModel:
                    value === "follow" ? "" : (preset?.defaultModel ?? ""),
                  providerId: value === "follow" ? prefs.providerId : "",
                });
              }}
              options={cloudPresetOptions}
            />
          </div>

          {prefs.cloudProvider === "follow" ? (
            <>
              {options && options.providers.length > 0 && (
                <div>
                  <span className="mb-1.5 block text-xs font-medium text-muted-foreground">
                    {t("podcast.transcript_provider")}
                  </span>
                  <Select
                    className="w-full"
                    ariaLabel={t("podcast.transcript_provider")}
                    value={prefs.providerId}
                    onChange={(value) => updatePrefs({ providerId: value })}
                    options={providerOptions}
                  />
                </div>
              )}
              <div>
                <span className="mb-1.5 block text-xs font-medium text-muted-foreground">
                  {t("podcast.transcript_cloud_model")}
                </span>
                <Input
                  type="text"
                  aria-label={t("podcast.transcript_cloud_model")}
                  value={prefs.cloudModel}
                  onChange={(event) =>
                    updatePrefs({ cloudModel: event.target.value })
                  }
                  placeholder={t(
                    "podcast.transcript_cloud_model_placeholder",
                    {
                      model: effectiveDefaultCloudModel,
                    },
                  )}
                  className="w-full"
                />
              </div>
            </>
          ) : (
            <>
              <div>
                <span className="mb-1.5 block text-xs font-medium text-muted-foreground">
                  {t("podcast.transcript_cloud_base_url")}
                </span>
                <Input
                  type="text"
                  aria-label={t("podcast.transcript_cloud_base_url")}
                  value={prefs.cloudBaseUrl}
                  onChange={(event) =>
                    updatePrefs({ cloudBaseUrl: event.target.value })
                  }
                  placeholder={selectedCloudPreset?.baseUrl || "https://"}
                  className="w-full"
                />
              </div>
              <div>
                <span className="mb-1.5 block text-xs font-medium text-muted-foreground">
                  {t("podcast.transcript_cloud_api_key")}
                </span>
                <Input
                  type="password"
                  aria-label={t("podcast.transcript_cloud_api_key")}
                  value={cloudApiKey}
                  onChange={(event) => setCloudApiKey(event.target.value)}
                  autoComplete="off"
                  placeholder={
                    savedCloudKeyAvailable
                      ? t("podcast.transcript_cloud_api_key_saved_placeholder")
                      : selectedCloudPreset?.needsKey === false
                        ? t("podcast.transcript_cloud_api_key_optional_placeholder")
                        : t("podcast.transcript_cloud_api_key_placeholder")
                  }
                  className="w-full"
                />
              </div>
              <div>
                <span className="mb-1.5 block text-xs font-medium text-muted-foreground">
                  {t("podcast.transcript_cloud_model")}
                </span>
                <Input
                  type="text"
                  aria-label={t("podcast.transcript_cloud_model")}
                  value={prefs.cloudModel}
                  onChange={(event) =>
                    updatePrefs({ cloudModel: event.target.value })
                  }
                  placeholder={
                    selectedCloudPreset?.defaultModel
                      ? t("podcast.transcript_cloud_model_placeholder", {
                          model: selectedCloudPreset.defaultModel,
                        })
                      : t("podcast.transcript_cloud_model_required_placeholder")
                  }
                  className="w-full"
                />
              </div>
            </>
          )}

          <p className="text-[11px] leading-relaxed text-muted-foreground">
            {t("podcast.transcript_cloud_hint")}
          </p>
          {prefs.cloudProvider === "custom" && (
            <p className="text-[11px] leading-relaxed text-muted-foreground">
              {t("podcast.transcript_cloud_custom_hint")}
            </p>
          )}
          {options && !cloudAvailable && (
            <p className="text-[11px] leading-relaxed text-warning">
              {t("podcast.transcript_cloud_missing")}
            </p>
          )}
        </div>
      ) : (
        <div className="flex flex-col gap-2.5">
          <div>
            <span className="mb-1.5 block text-xs font-medium text-muted-foreground">
              {t("podcast.transcript_local_binary")}
            </span>
            <Input
              type="text"
              aria-label={t("podcast.transcript_local_binary")}
              value={prefs.localBinary}
              onChange={(event) =>
                updatePrefs({ localBinary: event.target.value })
              }
              placeholder={
                options?.localBinary ||
                t("podcast.transcript_local_binary_placeholder")
              }
              className="w-full"
            />
          </div>
          <div>
            <span className="mb-1.5 block text-xs font-medium text-muted-foreground">
              {t("podcast.transcript_local_model")}
            </span>
            <Input
              type="text"
              aria-label={t("podcast.transcript_local_model")}
              value={prefs.localModel}
              onChange={(event) =>
                updatePrefs({ localModel: event.target.value })
              }
              placeholder={
                options?.localModel ||
                t("podcast.transcript_local_model_placeholder")
              }
              className="w-full"
            />
          </div>
          <p
            className={cn(
              "text-[11px] leading-relaxed",
              localStatusWarning
                ? "text-warning"
                : "text-muted-foreground",
            )}
          >
            {localStatusText}
          </p>
          <p className="text-[11px] leading-relaxed text-muted-foreground">
            {t("podcast.transcript_local_hint")}
          </p>
        </div>
      )}

      <div className="flex flex-col gap-2 border-t border-border/50 pt-3">
        <p className="text-[11px] leading-relaxed text-muted-foreground">
          {t("podcast.transcript_generate_hint")}
        </p>
        <Button
          size="sm"
          variant="primary"
          className="h-8 w-full rounded-lg text-xs"
          isDisabled={!canGenerate || submitting || processing}
          onPress={() => void handleGenerate()}
        >
          {submitting ? (
            <Spinner size="sm" />
          ) : (
            <Sparkles className="size-3.5" aria-hidden="true" />
          )}
          {transcript
            ? t("podcast.transcript_regenerate")
            : t("podcast.transcript_generate")}
        </Button>
      </div>
    </div>
  );

  const fastReady = options
    ? Boolean(options.translationFastReady || options.translationAIReady)
    : true;
  const polishedReady = options ? Boolean(options.translationAIReady) : true;
  const translateBusy = translating || submitting || processing;
  const hasBothModes = Boolean(fastTranslation && polishedTranslation);

  const translationPanel = (
    <div className="flex flex-col gap-3" data-testid="podcast-translation-panel">
      <div className="flex items-center justify-between gap-2">
        <span className="flex items-center text-sm font-semibold text-foreground">
          <Languages className="mr-1.5 size-4" aria-hidden="true" />
          {t("podcast.transcript_translate_title")}
          <InfoHint
            text={t("podcast.transcript_translate_diff_hint")}
            className="-ml-0.5 align-middle"
          />
        </span>
        {activeTranslation && (
          <Chip
            variant="tertiary"
            className="inline-flex items-center gap-1 text-[11px] whitespace-nowrap"
          >
            {activeTranslationMode === "polished"
              ? t("podcast.transcript_translate_mode_polished")
              : t("podcast.transcript_translate_mode_fast")}
          </Chip>
        )}
      </div>

      <div>
        <span className="mb-1.5 block text-xs font-medium text-muted-foreground">
          {t("podcast.transcript_translate_target")}
        </span>
        <Select
          className="w-full"
          ariaLabel={t("podcast.transcript_translate_target")}
          value={prefs.translationTarget}
          onChange={(value) => updatePrefs({ translationTarget: value })}
          options={translationTargetOptions}
        />
      </div>

      {activeTranslation && (
        <div className="flex flex-col gap-2.5 rounded-xl border border-border/60 bg-secondary/30 p-3">
          {(activeTranslation.provider || activeTranslation.model) && (
            <p className="text-[11px] leading-relaxed text-muted-foreground">
              {activeTranslation.provider}
              {activeTranslation.provider && activeTranslation.model ? " · " : ""}
              {activeTranslation.model}
            </p>
          )}
          {activeTranslation.complete === false && (
            <p className="text-[11px] leading-relaxed text-muted-foreground">
              {t("podcast.transcript_translate_partial_hint")}
            </p>
          )}
          {hasBothModes && (
            <div>
              <span className="mb-1 block text-[11px] font-medium text-muted-foreground">
                {t("podcast.transcript_translate_saved_mode")}
              </span>
              <ToggleButtonGroup
                selectionMode="single"
                size="sm"
                className="grid w-full grid-cols-2 gap-1.5"
                selectedKeys={[activeTranslationMode ?? "fast"]}
                onSelectionChange={(keys) => {
                  const next = [...keys][0];
                  if (next === "fast" || next === "polished") {
                    updatePrefs({ translationMode: next });
                  }
                }}
              >
                <ToggleButton
                  id="fast"
                  className="h-7 w-full gap-1 text-[11px]"
                >
                  <Zap className="size-3 shrink-0" aria-hidden="true" />
                  {t("podcast.transcript_translate_mode_fast")}
                </ToggleButton>
                <ToggleButton
                  id="polished"
                  className="h-7 w-full gap-1 text-[11px]"
                >
                  <Sparkles className="size-3 shrink-0" aria-hidden="true" />
                  {t("podcast.transcript_translate_mode_polished")}
                </ToggleButton>
              </ToggleButtonGroup>
            </div>
          )}
          <div>
            <span className="mb-1 block text-[11px] font-medium text-muted-foreground">
              {t("podcast.transcript_translate_display")}
            </span>
            <ToggleButtonGroup
              selectionMode="single"
              size="sm"
              className="grid w-full grid-cols-3 gap-1.5"
              selectedKeys={[prefs.translationDisplay]}
              onSelectionChange={(keys) => {
                const next = [...keys][0];
                if (
                  next === "original" ||
                  next === "bilingual" ||
                  next === "translated"
                ) {
                  updatePrefs({ translationDisplay: next });
                }
              }}
            >
              <ToggleButton
                id="original"
                className="h-7 w-full text-[11px]"
              >
                {t("podcast.transcript_translate_display_original")}
              </ToggleButton>
              <ToggleButton
                id="bilingual"
                className="h-7 w-full text-[11px]"
              >
                {t("podcast.transcript_translate_display_bilingual")}
              </ToggleButton>
              <ToggleButton
                id="translated"
                className="h-7 w-full text-[11px]"
              >
                {t("podcast.transcript_translate_display_translated")}
              </ToggleButton>
            </ToggleButtonGroup>
          </div>
        </div>
      )}

      <div className="grid grid-cols-2 gap-2">
        <Button
          size="sm"
          variant="secondary"
          className="h-auto min-h-[4.5rem] w-full flex-col items-start gap-1 whitespace-normal rounded-xl px-3 py-2.5 text-left"
          isDisabled={!fastReady || translateBusy}
          onPress={() => void handleTranslate("fast")}
        >
          <span className="flex items-center gap-1.5 text-xs font-semibold">
            <Zap className="size-3.5 shrink-0" aria-hidden="true" />
            {fastTranslation?.complete === false
              ? t("podcast.transcript_translate_resume_fast")
              : fastTranslation
                ? t("podcast.transcript_translate_retry_fast")
                : t("podcast.transcript_translate_mode_fast")}
          </span>
          <span className="text-[11px] font-normal leading-snug text-muted-foreground">
            {t("podcast.transcript_translate_fast_hint")}
          </span>
        </Button>
        <Button
          size="sm"
          variant="secondary"
          className="h-auto min-h-[4.5rem] w-full flex-col items-start gap-1 whitespace-normal rounded-xl px-3 py-2.5 text-left"
          isDisabled={!polishedReady || translateBusy}
          onPress={() => void handleTranslate("polished")}
        >
          <span className="flex items-center gap-1.5 text-xs font-semibold">
            <Sparkles className="size-3.5 shrink-0" aria-hidden="true" />
            {polishedTranslation?.complete === false
              ? t("podcast.transcript_translate_resume_polished")
              : polishedTranslation
                ? t("podcast.transcript_translate_retry_polished")
                : t("podcast.transcript_translate_mode_polished")}
          </span>
          <span className="text-[11px] font-normal leading-snug text-muted-foreground">
            {options?.translationModel
              ? t("podcast.transcript_translate_polished_hint_model", {
                  model: options.translationModel,
                })
              : t("podcast.transcript_translate_polished_hint")}
          </span>
        </Button>
      </div>

      {!fastReady && (
        <p className="text-[11px] leading-relaxed text-warning">
          {t("podcast.transcript_translate_fast_unavailable")}
        </p>
      )}
      {!polishedReady && (
        <p className="text-[11px] leading-relaxed text-warning">
          {t("podcast.transcript_translate_polished_unavailable")}
        </p>
      )}
      {translating && (
        <p className="flex items-center gap-1.5 text-[11px] leading-relaxed text-muted-foreground">
          <Spinner size="sm" className="size-3" />
          {t("podcast.transcript_translate_running_hint")}
        </p>
      )}
    </div>
  );

  return (
    <section
      className={cn(
        !embedded && "mt-7 border-t border-border/40 pt-6 sm:mt-8",
      )}
      data-testid="podcast-transcript"
      aria-label={t("podcast.transcript_title")}
    >
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0 flex-1">
          {!embedded && (
            <h2 className="flex items-center gap-1.5 text-sm font-semibold text-foreground">
              <Captions className="size-4 shrink-0 text-muted-foreground" aria-hidden="true" />
              {t("podcast.transcript_title")}
            </h2>
          )}
          {transcript && (
            <div
              className={cn(
                "flex flex-wrap items-center gap-y-1.5",
                !embedded && "mt-1",
              )}
            >
              {variantControl}
              {metaParts.length > 0 && (
                <InfoHint
                  text={metaParts.join(" · ")}
                  contentTestId="podcast-transcript-meta"
                  className="-ml-0.5 align-middle"
                />
              )}
            </div>
          )}
        </div>

        <div className="flex shrink-0 items-center gap-0.5">
          {transcript && (
            <>
              <Popover.Root
                isOpen={translationOpen}
                onOpenChange={setTranslationOpen}
              >
                <Popover.Trigger>
                  <Button
                    isIconOnly
                    size="sm"
                    variant={translationVisible ? "secondary" : "ghost"}
                    aria-label={t("podcast.transcript_translate_title")}
                    aria-pressed={translationVisible}
                    className={cn(
                      "size-8 rounded-full",
                      !translationVisible && "text-muted-foreground",
                    )}
                  >
                    <Languages className="size-4" />
                  </Button>
                </Popover.Trigger>
                <Popover.Content
                  placement="bottom end"
                  className="max-h-[calc(100vh-6rem)] w-[24rem] max-w-[calc(100vw-1.5rem)] overflow-y-auto p-3"
                >
                  {translationPanel}
                </Popover.Content>
              </Popover.Root>
              <Button
                isIconOnly
                size="sm"
                variant={followPlayback ? "secondary" : "ghost"}
                aria-label={t("podcast.transcript_follow")}
                aria-pressed={followPlayback}
                className={cn(
                  "size-8 rounded-full",
                  !followPlayback && "text-muted-foreground",
                )}
                onPress={() => setFollowPlayback((v) => !v)}
              >
                <LocateFixed className="size-4" />
              </Button>
              {sources.length > 0 && (
                <Button
                  isIconOnly
                  size="sm"
                  variant="ghost"
                  aria-label={t("podcast.transcript_refetch")}
                  className="size-8 rounded-full text-muted-foreground"
                  isDisabled={processing || submitting}
                  onPress={() => void handleFetch()}
                >
                  <RefreshCw
                    className={cn("size-4", submitting && "animate-spin")}
                  />
                </Button>
              )}
              <Button
                isIconOnly
                size="sm"
                variant="ghost"
                aria-label={
                  collapsed
                    ? t("podcast.transcript_expand")
                    : t("podcast.transcript_collapse")
                }
                aria-expanded={!collapsed}
                className="size-8 rounded-full text-muted-foreground"
                onPress={() => setCollapsed((v) => !v)}
              >
                {collapsed ? (
                  <ChevronDown className="size-4" />
                ) : (
                  <ChevronUp className="size-4" />
                )}
              </Button>
            </>
          )}

          {!showEmptyActions && (
            <Popover.Root isOpen={settingsOpen} onOpenChange={setSettingsOpen}>
              <Popover.Trigger>
                <Button
                  size="sm"
                  variant="ghost"
                  aria-label={t("podcast.transcript_settings")}
                  className="h-8 gap-1.5 rounded-full px-2.5 text-xs text-muted-foreground"
                >
                  <SlidersHorizontal className="size-3.5 shrink-0" />
                  <span className="hidden sm:inline">
                    {t("podcast.transcript_settings")}
                  </span>
                </Button>
              </Popover.Trigger>
              <Popover.Content
                placement="bottom end"
                className="max-h-[calc(100vh-6rem)] w-[24rem] max-w-[calc(100vw-1.5rem)] overflow-y-auto p-3"
              >
                {settingsPanel}
              </Popover.Content>
            </Popover.Root>
          )}
        </div>
      </div>

      {loading && !status ? (
        <div className="mt-3 flex items-center gap-2 text-xs text-muted-foreground">
          <Spinner size="sm" />
          {t("podcast.transcript_loading")}
        </div>
      ) : loadError && !status ? (
        <div
          className="mt-3 flex items-center gap-2.5 rounded-xl border border-destructive/30 bg-destructive/8 px-3 py-2.5 text-xs text-destructive"
          role="alert"
        >
          <AlertCircle className="size-4 shrink-0" aria-hidden="true" />
          <span className="min-w-0 flex-1 break-words">
            {t("podcast.transcript_load_failed")}: {loadError}
          </span>
          <Button
            size="sm"
            variant="ghost"
            className="h-7 shrink-0 rounded-lg px-2 text-xs"
            onPress={() => void loadStatus()}
          >
            {t("podcast.retry")}
          </Button>
        </div>
      ) : (
        <>
          {actionError && (
            <div
              className="mt-3 flex items-start gap-2 rounded-xl border border-destructive/30 bg-destructive/8 px-3 py-2.5 text-xs text-destructive"
              role="alert"
            >
              <AlertCircle className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
              <span className="min-w-0 flex-1 break-words">{actionError}</span>
            </div>
          )}

          {renderJob()}
          {renderTranslationJob()}

          {transcript ? (
            !collapsed && (
              <div className="mt-3">
                <div
                  ref={listRef}
                  className="relative max-h-[26rem] overflow-y-auto overscroll-contain rounded-xl bg-secondary/40 px-1.5 py-1.5"
                  data-testid="podcast-transcript-list"
                >
                  {segments.length > 0 ? (
                    segments.map((seg, index) => {
                      const isActive = index === activeIndex;
                      return (
                        <button
                          key={`${index}-${Math.round(seg.start * 1000)}`}
                          ref={(el) => {
                            cueRefs.current[index] = el;
                          }}
                          type="button"
                          data-testid="podcast-transcript-cue"
                          data-active={isActive ? "true" : undefined}
                          aria-current={isActive ? "true" : undefined}
                          disabled={!entry.enclosureUrl}
                          onClick={() => handleCueClick(seg.start)}
                          className={cn(
                            "group flex w-full items-baseline gap-2.5 rounded-lg px-2 py-1.5 text-left text-[14px] leading-6 transition-colors [content-visibility:auto] [contain-intrinsic-size:auto_42px]",
                            isActive
                              ? "bg-primary/10 font-medium text-foreground"
                              : "text-foreground/80 hover:bg-item-hover hover:text-foreground",
                            !entry.enclosureUrl && "cursor-default",
                          )}
                        >
                          <span
                            className={cn(
                              "w-[3.25rem] shrink-0 text-right text-[11px] tabular-nums",
                              isActive
                                ? "font-semibold text-primary"
                                : "text-muted-foreground/80",
                            )}
                          >
                            {formatTranscriptTime(seg.start)}
                          </span>
                          <span className="min-w-0 flex-1 break-words">
                            {seg.speaker && (
                              <span className="mr-1.5 text-xs font-semibold text-muted-foreground">
                                {seg.speaker}
                              </span>
                            )}
                            {translationVisible &&
                            prefs.translationDisplay === "translated"
                              ? translationSegments[index] || seg.text
                              : seg.text}
                            {translationBilingual &&
                              translationSegments[index] && (
                                <span
                                  data-testid="podcast-transcript-translation"
                                  className={cn(
                                    "mt-0.5 block text-[13px] leading-5",
                                    isActive
                                      ? "text-foreground/75"
                                      : "text-muted-foreground",
                                  )}
                                >
                                  {translationSegments[index]}
                                </span>
                              )}
                          </span>
                          {entry.enclosureUrl && (
                            <Play
                              aria-hidden="true"
                              className={cn(
                                "size-3 shrink-0 self-center transition-opacity",
                                isActive
                                  ? "text-primary opacity-70"
                                  : "text-muted-foreground opacity-0 group-hover:opacity-60 group-focus-visible:opacity-60",
                              )}
                            />
                          )}
                        </button>
                      );
                    })
                  ) : (
                    <p className="whitespace-pre-line break-words px-2 py-1.5 text-[14px] leading-7 text-foreground/80">
                      {transcript.text}
                    </p>
                  )}
                </div>
              </div>
            )
          ) : job ? null : submitting ? (
            <div className="mt-3 flex items-center gap-2 text-xs text-muted-foreground">
              <span
                aria-hidden="true"
                className="size-3.5 animate-spin rounded-full border-2 border-border border-t-muted-foreground"
              />
              {sources.length > 0
                ? t("podcast.transcript_auto_fetching")
                : t("podcast.transcript_loading")}
            </div>
          ) : showEmptyActions ? (
            <div className="mt-3 flex flex-col gap-3 rounded-xl border border-dashed border-border/70 bg-secondary/25 px-4 py-4 sm:flex-row sm:items-center sm:justify-between">
              <div className="flex min-w-0 items-start gap-2.5">
                <Captions
                  className="mt-0.5 size-4 shrink-0 text-muted-foreground"
                  aria-hidden="true"
                />
                <p className="text-xs leading-relaxed text-muted-foreground">
                  {t("podcast.transcript_empty")}
                </p>
              </div>
              <div className="flex shrink-0 flex-wrap items-center gap-1.5">
                <Button
                  size="sm"
                  variant="secondary"
                  className="h-8 gap-1.5 rounded-lg px-3 text-xs"
                  isDisabled={submitting}
                  onPress={() => void handleFetch()}
                >
                  <RefreshCw className="size-3.5" aria-hidden="true" />
                  {sources.length > 0
                    ? t("podcast.transcript_fetch")
                    : t("podcast.transcript_fetch_feed")}
                </Button>
                <div className="inline-flex items-stretch overflow-hidden rounded-lg">
                  <Button
                    size="sm"
                    variant="primary"
                    className="h-8 min-w-0 gap-1.5 rounded-none px-3 text-xs"
                    isDisabled={!canGenerate || submitting || processing}
                    onPress={() => void handleGenerate()}
                  >
                    {submitting ? (
                      <Spinner size="sm" />
                    ) : (
                      <Sparkles className="size-3.5" aria-hidden="true" />
                    )}
                    {t("podcast.transcript_generate")}
                  </Button>
                  <Popover.Root isOpen={settingsOpen} onOpenChange={setSettingsOpen}>
                    <Popover.Trigger>
                      <Button
                        isIconOnly
                        size="sm"
                        variant="primary"
                        aria-label={t("podcast.transcript_settings")}
                        className="h-8 w-8 min-w-0 rounded-none border-l border-primary-foreground/25 px-0"
                        isDisabled={submitting || processing}
                      >
                        <Settings className="size-3.5" aria-hidden="true" />
                      </Button>
                    </Popover.Trigger>
                    <Popover.Content
                      placement="bottom end"
                      className="max-h-[calc(100vh-6rem)] w-[24rem] max-w-[calc(100vw-1.5rem)] overflow-y-auto p-3"
                    >
                      {settingsPanel}
                    </Popover.Content>
                  </Popover.Root>
                </div>
              </div>
            </div>
          ) : null}
        </>
      )}

      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={cancelTranslationDialogOpen}
          onOpenChange={(open) => {
            if (!open && !cancellingTranslation) setCancelTranslationDialogOpen(false);
          }}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-sm">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("podcast.transcript_translate_cancel_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <p className="text-sm leading-relaxed text-muted-foreground">
                  {t("podcast.transcript_translate_cancel_body")}
                </p>
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  isDisabled={cancellingTranslation}
                  onPress={() => setCancelTranslationDialogOpen(false)}
                >
                  {t("podcast.transcript_translate_cancel_continue")}
                </Button>
                <Button
                  size="sm"
                  variant="ghost"
                  isDisabled={cancellingTranslation}
                  onPress={() => void handleCancelTranslation(false)}
                >
                  {t("podcast.transcript_translate_cancel_discard")}
                </Button>
                <Button
                  size="sm"
                  isDisabled={cancellingTranslation}
                  onPress={() => void handleCancelTranslation(true)}
                >
                  {cancellingTranslation && <Spinner size="sm" className="size-3" />}
                  {t("podcast.transcript_translate_cancel_save")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>
    </section>
  );
}
