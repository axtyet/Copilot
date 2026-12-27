import { useState, useEffect, useCallback, useMemo } from "react";
import { useTranslation } from "react-i18next";
import { useSettingsDirty } from "@/stores/settings-dirty-store";
import { useQueryClient } from "@tanstack/react-query";
import { updateGeneralSettings } from "@/api";
import { cn } from "@/lib/utils";
import {
  ChevronRight,
  SlidersHorizontal,
  Wrench,
} from "lucide-react";
import { Switch } from "@/components/ui/switch";
import { SegmentedControl } from "@/components/ui/segmented-control";
import {
  SectionCard,
  SettingRow,
} from "@/components/settings/settings-primitives";
import { useGeneralSettings } from "@/hooks/useGeneralSettings";
import { VideoEmbedSettings } from "@/components/settings/tabs/VideoEmbedSettings";
import { setUISetting, useUISettingKey } from "@/hooks/useUISettings";
import { setUILang } from "@/lib/ui-lang";
import { AreaMount } from "@/plugins/AreaHost";

type Language = "zh" | "en";

export function GeneralSettings() {
  const { t, i18n } = useTranslation();
  const queryClient = useQueryClient();
  const { data: generalSettings, isLoading: isGeneralSettingsLoading } =
    useGeneralSettings();
  const [fallbackUA, setFallbackUA] = useState("");
  /** 插件导出的落盘目录（空 = 走浏览器下载）；与 UA 同属「点保存」这一档 */
  const [exportDir, setExportDir] = useState("");
  const [autoReadability, setAutoReadability] = useState(false);
  const [isSaving, setIsSaving] = useState(false);
  const [saveStatus, setSaveStatus] = useState<"idle" | "success" | "error">(
    "idle",
  );
  /** 高级分区默认折叠：草稿留在本组件 state，收起再展开不丢 */
  const [advancedOpen, setAdvancedOpen] = useState(false);

  useEffect(() => {
    if (!generalSettings) return;

    setFallbackUA(generalSettings.fallbackUserAgent || "");
    setExportDir(generalSettings.exportDir || "");
    setAutoReadability(generalSettings.autoReadability || false);
  }, [generalSettings]);

  const settingsDisabled = isGeneralSettingsLoading || !generalSettings;

  /** R18 保护（默认开）：开启后 R18 订阅条目在列表/预览里整卡模糊，详情清晰 */
  const r18Protection = useUISettingKey("r18Protection");

  /**
   * 12-7：本页只有「后备 UA」是要点保存的（其余开关是即时写入），
   * 所以脏判断只盯这一格；登记后切页/关设置时会问一句。
   */
  const uaDirty =
    !!generalSettings &&
    (fallbackUA !== (generalSettings.fallbackUserAgent || "") ||
      exportDir !== (generalSettings.exportDir || ""));
  useSettingsDirty("general", uaDirty, t("settings.dirty_label_general"), () =>
    handleSaveFallbackUA(),
  );

  const handleSaveFallbackUA = async () => {
    if (!generalSettings) return;

    setIsSaving(true);
    setSaveStatus("idle");
    try {
      await updateGeneralSettings({
        ...generalSettings,
        fallbackUserAgent: fallbackUA,
        exportDir,
        autoReadability,
      });
      queryClient.invalidateQueries({ queryKey: ["generalSettings"] });
      setSaveStatus("success");
      setTimeout(() => setSaveStatus("idle"), 2000);
    } catch {
      setSaveStatus("error");
    } finally {
      setIsSaving(false);
    }
  };

  const handleAutoReadabilityChange = useCallback(
    async (checked: boolean) => {
      if (!generalSettings) return;

      setAutoReadability(checked);
      try {
        await updateGeneralSettings({
          ...generalSettings,
          fallbackUserAgent: generalSettings.fallbackUserAgent,
          exportDir: generalSettings.exportDir ?? "",
          autoReadability: checked,
        });
        queryClient.invalidateQueries({ queryKey: ["generalSettings"] });
      } catch {
        // Revert on error
        setAutoReadability(!checked);
      }
    },
    [generalSettings, queryClient],
  );

  const languageOptions = useMemo(
    () => [
      { value: "zh" as Language, label: t("language.zh") },
      { value: "en" as Language, label: t("language.en") },
    ],
    [t],
  );

  // 21 批：改语言走 lib/ui-lang（本地立即生效 + 防抖写服务端，跨设备一致）
  const changeLanguage = (lng: Language) => {
    setUILang(lng);
  };

  const inputClass =
    "h-9 w-full min-w-0 rounded-field border border-border bg-background px-3 text-sm focus:border-primary focus:ring-2 focus:ring-primary/30 focus:outline-none";

  return (
    <div className="space-y-5">
      {/* 基础：语言 / 自动阅读模式 / R18 保护（草图 B：一张卡内三行，分隔线隔开） */}
      <SectionCard
        icon={<SlidersHorizontal className="size-4" strokeWidth={1.75} />}
        title={t("settings.basic")}
      >
        <div className="divide-y divide-border/50">
          <SettingRow
            label={t("language.label")}
            hint={t("language.description")}
          >
            <SegmentedControl
              className="shrink-0"
              value={(i18n.language as Language) || "zh"}
              onValueChange={changeLanguage}
              options={languageOptions}
            />
          </SettingRow>

          <SettingRow
            label={t("settings.auto_readability")}
            hint={t("settings.auto_readability_description")}
          >
            <Switch
              className="shrink-0"
              checked={autoReadability}
              onCheckedChange={handleAutoReadabilityChange}
              disabled={settingsDisabled}
              aria-label={t("settings.auto_readability")}
            />
          </SettingRow>

          {/* R18 保护：开启后属于 R18 订阅的条目在列表/预览里整卡模糊，详情仍清晰 */}
          <SettingRow
            label={t("settings.r18_protection")}
            hint={t("settings.r18_protection_description")}
          >
            <Switch
              className="shrink-0"
              checked={r18Protection}
              onCheckedChange={(checked) =>
                setUISetting("r18Protection", checked)
              }
              aria-label={t("settings.r18_protection")}
            />
          </SettingRow>
        </div>
      </SectionCard>

      {/* 正文视频：白名单 / 未知站点点击加载；直接视频文件无需配置 */}
      <VideoEmbedSettings />

      {/* 高级：默认折叠为一行摘要，展开后保留导出目录 / 备用 UA 两项与保存按钮 */}
      <section
        className="overflow-hidden rounded-2xl border border-border/60 bg-card/30 shadow-nf-sm"
        data-testid="general-advanced-collapsible"
      >
        <button
          type="button"
          aria-expanded={advancedOpen}
          aria-controls="general-advanced-body"
          onClick={() => setAdvancedOpen((open) => !open)}
          className="flex w-full items-center gap-2 px-4 py-3.5 text-left transition-colors hover:bg-secondary/30 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring"
        >
          <ChevronRight
            className={cn(
              "size-4 shrink-0 text-muted-foreground transition-transform duration-150",
              advancedOpen && "rotate-90",
            )}
            aria-hidden="true"
          />
          <span className="flex size-8 shrink-0 items-center justify-center rounded-[var(--radius)] bg-primary/10 text-primary">
            <Wrench className="size-4" strokeWidth={1.75} />
          </span>
          <span className="flex min-w-0 flex-1 flex-col">
            <span className="text-sm font-semibold text-foreground">
              {t("settings.advanced")}
            </span>
            <span className="truncate text-xs text-muted-foreground">
              {t("settings.advanced_summary")}
            </span>
          </span>
          <span className="shrink-0 rounded-md bg-secondary/60 px-2 py-0.5 text-xs tabular-nums text-muted-foreground">
            {t("settings.advanced_count", { count: 2 })}
          </span>
        </button>
        {advancedOpen && (
          <div
            id="general-advanced-body"
            className="divide-y divide-border/50 border-t border-border/50 px-3 py-1.5"
          >
            <SettingRow
              label={t("settings.export_dir")}
              hint={t("settings.export_dir_description")}
            >
              <input
                type="text"
                value={exportDir}
                onChange={(e) => setExportDir(e.target.value)}
                disabled={settingsDisabled}
                placeholder={t("settings.export_dir_placeholder")}
                className={cn(inputClass, "w-64 max-w-full shrink-0")}
              />
            </SettingRow>
            <SettingRow
              label={t("settings.fallback_ua")}
              hint={t("settings.fallback_ua_description")}
            >
              <input
                type="text"
                value={fallbackUA}
                onChange={(e) => setFallbackUA(e.target.value)}
                disabled={settingsDisabled}
                placeholder={t("settings.fallback_ua_placeholder")}
                className={cn(inputClass, "w-64 max-w-full shrink-0")}
              />
              <button
                type="button"
                onClick={handleSaveFallbackUA}
                disabled={isSaving || settingsDisabled}
                className={cn(
                  "h-9 rounded-[var(--radius)] px-3 text-sm font-medium transition-colors shrink-0",
                  "bg-primary text-primary-foreground hover:bg-primary/90",
                  "disabled:cursor-not-allowed disabled:opacity-50",
                  saveStatus === "success" && "bg-green-600 hover:bg-green-600",
                  saveStatus === "error" && "bg-destructive hover:bg-destructive",
                )}
              >
                {isSaving
                  ? t("settings.saving")
                  : saveStatus === "success"
                    ? t("settings.saved")
                    : t("settings.save")}
              </button>
            </SettingRow>
          </div>
        )}
      </section>

      {/* K0 · F1：设置页「通用」分区挂点；没有贡献时不渲染 */}
      <AreaMount
        area="settings.general"
        variant="settings"
        selection={{}}
        wrapperClassName="space-y-3"
      />
    </div>
  );
}
