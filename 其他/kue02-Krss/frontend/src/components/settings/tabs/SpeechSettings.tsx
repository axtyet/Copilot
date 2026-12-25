import { useEffect, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { Input } from "@heroui/react";
import { Select } from "@/components/ui/select";
import { setUISetting, useUISettingKey } from "@/hooks/useUISettings";
import { getAISettings } from "@/api";
import type { AIProviderConfig } from "@/types/settings";
import {
  isSpeechSupported,
  listVoices,
} from "@/lib/speech/browser-speech-engine";
import { SPEECH_RATES as RATE_VALUES } from "@/lib/speech/rate";


/**
 * 56 / PART 3：文本朗读设置（引擎 + 语音 + 语速）。
 *
 * - 引擎落在 `useUISettings().ttsEngine`（browser = 浏览器 Web Speech；cloud = 后端 /api/tts）；
 * - 云端服务商 `ttsProviderId`：空 = 跟随当前使用中的 AI 服务商；也可指定一条
 *   只用于 TTS 的提供商（在「AI 服务商」里新增，填 OpenAI 兼容地址）；
 * - 云端模型/音色 `ttsCloudModel` / `ttsCloudVoice`：留空则用后端 ai.tts_model / ai.tts_voice；
 * - 语速落在 `ttsRate`，浏览器语音落在 `ttsVoiceURI`（设备级）；
 * - 浏览器不支持 Web Speech 且选的是 browser 引擎时给出说明。
 */
export function SpeechSettings() {
  const { t } = useTranslation();
  const ttsRate = useUISettingKey("ttsRate");
  const ttsVoiceURI = useUISettingKey("ttsVoiceURI");
  const ttsEngine = useUISettingKey("ttsEngine");
  const ttsCloudVoice = useUISettingKey("ttsCloudVoice");
  const ttsCloudModel = useUISettingKey("ttsCloudModel");
  const ttsProviderId = useUISettingKey("ttsProviderId");
  const supported = isSpeechSupported();
  const isCloud = ttsEngine === "cloud";

  const [voices, setVoices] = useState(() => listVoices());
  const [providers, setProviders] = useState<AIProviderConfig[]>([]);

  // 拉 AI 服务商列表，供云端 TTS 选择（不阻塞设置页渲染，失败就只留「跟随」）。
  useEffect(() => {
    let alive = true;
    getAISettings()
      .then((data) => {
        if (!alive) return;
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
                  apiKey: "",
                  placeholder: true,
                },
              ];
        setProviders(list.filter((item) => !item.placeholder));
      })
      .catch(() => {
        if (alive) setProviders([]);
      });
    return () => {
      alive = false;
    };
  }, []);

  // 部分浏览器首次 getVoices() 为空，等 voiceschanged 再取一次。
  useEffect(() => {
    if (!supported) return;
    const refresh = () => setVoices(listVoices());
    refresh();
    if (typeof window === "undefined" || !("speechSynthesis" in window)) {
      return;
    }
    window.speechSynthesis.addEventListener?.("voiceschanged", refresh);
    return () => {
      window.speechSynthesis.removeEventListener?.("voiceschanged", refresh);
    };
  }, [supported]);

  const engineOptions = useMemo(
    () => [
      { value: "browser", label: t("settings.tts_engine_browser") },
      { value: "cloud", label: t("settings.tts_engine_cloud") },
    ],
    [t],
  );

  const providerOptions = useMemo(
    () => [
      { value: "", label: t("settings.tts_provider_follow") },
      ...providers.map((item) => ({
        value: item.id,
        label: item.name,
        hint: item.baseUrl,
      })),
    ],
    [providers, t],
  );

  const selectedProvider = providers.find((item) => item.id === ttsProviderId);

  const voiceOptions = useMemo(
    () => [
      { value: "", label: t("settings.tts_voice_default") },
      ...voices.map((voice) => ({
        value: voice.voiceURI,
        label: voice.name,
        hint: voice.lang,
      })),
    ],
    [voices, t],
  );

  const rateOptions = useMemo(
    () =>
      RATE_VALUES.map((value) => ({
        value: String(value),
        label: `${value}×`,
      })),
    [],
  );

  return (
    <div className="flex flex-col gap-4 px-1 py-2">
      {/* 引擎 */}
      <div className="flex flex-col gap-2">
        <div className="flex items-center justify-between gap-3">
          <span className="text-sm font-medium">{t("settings.tts_engine")}</span>
          <Select
            className="w-56"
            ariaLabel={t("settings.tts_engine")}
            value={ttsEngine}
            onChange={(value) =>
              setUISetting("ttsEngine", value as "browser" | "cloud")
            }
            options={engineOptions}
          />
        </div>
        {isCloud ? (
          <span className="text-xs text-muted-foreground">
            {t("settings.tts_engine_cloud_hint")}
          </span>
        ) : null}
      </div>

      {isCloud ? (
        <>
          {/* 云端服务商 */}
          <div className="flex flex-col gap-2">
            <div className="flex items-center justify-between gap-3">
              <span className="text-sm font-medium">
                {t("settings.tts_provider")}
              </span>
              <Select
                className="w-56"
                ariaLabel={t("settings.tts_provider")}
                value={ttsProviderId}
                onChange={(value) => setUISetting("ttsProviderId", value)}
                options={providerOptions}
              />
            </div>
            <span className="text-xs text-muted-foreground">
              {t("settings.tts_provider_hint")}
            </span>
          </div>

          {/* 云端模型 */}
          <div className="flex flex-col gap-2">
            <div className="flex items-center justify-between gap-3">
              <span className="text-sm font-medium">
                {t("settings.tts_cloud_model")}
              </span>
              <Input
                className="w-56"
                aria-label={t("settings.tts_cloud_model")}
                value={ttsCloudModel}
                placeholder={selectedProvider?.model || "tts-1"}
                onChange={(e) => setUISetting("ttsCloudModel", e.target.value)}
              />
            </div>
            <span className="text-xs text-muted-foreground">
              {t("settings.tts_cloud_model_hint")}
            </span>
          </div>

          {/* 云端音色 */}
          <div className="flex flex-col gap-2">
            <div className="flex items-center justify-between gap-3">
              <span className="text-sm font-medium">
                {t("settings.tts_cloud_voice")}
              </span>
              <Input
                className="w-56"
                aria-label={t("settings.tts_cloud_voice")}
                value={ttsCloudVoice}
                placeholder="alloy"
                onChange={(e) => setUISetting("ttsCloudVoice", e.target.value)}
              />
            </div>
            <span className="text-xs text-muted-foreground">
              {t("settings.tts_cloud_voice_hint")}
            </span>
          </div>
        </>
      ) : (
        <div className="flex flex-col gap-2">
          <div className="flex items-center justify-between gap-3">
            <span className="text-sm font-medium">
              {t("settings.tts_voice")}
            </span>
            <Select
              className="w-56"
              ariaLabel={t("settings.tts_voice")}
              value={ttsVoiceURI}
              onChange={(value) => setUISetting("ttsVoiceURI", value)}
              options={voiceOptions}
              disabled={!supported}
            />
          </div>
          <span className="text-xs text-muted-foreground">
            {t("settings.tts_voice_hint")}
          </span>
        </div>
      )}

      {/* 语速（两种引擎通用） */}
      <div className="flex flex-col gap-2">
        <div className="flex items-center justify-between gap-3">
          <span className="text-sm font-medium">{t("settings.tts_rate")}</span>
          <Select
            className="w-32"
            ariaLabel={t("settings.tts_rate")}
            value={String(ttsRate)}
            onChange={(value) => setUISetting("ttsRate", Number(value))}
            options={rateOptions}
            disabled={!isCloud && !supported}
          />
        </div>
      </div>

      {!isCloud && !supported ? (
        <span className="text-xs text-warning">
          {t("entry.tts_unsupported")}
        </span>
      ) : null}
    </div>
  );
}
