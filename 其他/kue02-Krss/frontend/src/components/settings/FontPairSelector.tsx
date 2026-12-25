import type { ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import { RotateCcw } from "lucide-react";

import { useLocalFonts } from "@/hooks/useLocalFonts";
import {
  localFontValue,
  readingFonts,
} from "@/lib/reading-fonts";
import { SegmentedControl } from "@/components/ui/segmented-control";
import { Select } from "@/components/ui/select";
import { cn } from "@/lib/utils";

/** 中英分体字体值：`fontFamilyCjk === undefined` 表示同一字体模式。 */
export interface FontPairValue {
  fontFamily?: string;
  fontFamilyCjk?: string;
}

export interface FontPairNext {
  fontFamily: string;
  fontFamilyCjk?: string;
}

/**
 * 中英分体字体选择器（正文角色与「界面字体」共用）。
 *
 * - 同一字体：一个下拉框同时管中英文；`fontFamilyCjk === undefined`。
 * - 分别设置：中文字体 / 英文字体两个下拉框；中文字体允许 `""`（跟随主题）。
 * - 重置图标只在对应值被改过（非默认）时出现。
 */
export function FontPairSelector({
  value,
  onChange,
  label,
  ariaLabel,
  className,
}: {
  value: FontPairValue;
  onChange: (next: FontPairNext) => void;
  /** 可选的区块标题（如角色面板里的「字体」）；设置行已有外层标题时可省略。 */
  label?: ReactNode;
  /** 同一字体模式下下拉框的无障碍名（省略则用「字体」）。 */
  ariaLabel?: string;
  className?: string;
}) {
  const { t } = useTranslation();
  const localFonts = useLocalFonts();

  const options = [
    // 空值必须是真实存在的一项：否则 Select 会退回 placeholder，看不出当前是跟随主题。
    { value: "", label: t("reading_font.theme_default") },
    ...readingFonts
      .filter((font) => font.value !== "")
      .map((font) => ({ value: font.value, label: t(`reading_font.${font.labelKey}`) })),
    ...localFonts.map((font) => ({ value: localFontValue(font.id), label: font.name })),
  ];

  const latin = typeof value.fontFamily === "string" ? value.fontFamily.trim() : "";
  const split = value.fontFamilyCjk !== undefined;
  const cjk = split
    ? typeof value.fontFamilyCjk === "string"
      ? value.fontFamilyCjk.trim()
      : ""
    : latin;

  const resetButton = (onReset: () => void) => (
    <Button
      size="sm"
      variant="ghost"
      isIconOnly
      aria-label={t("appearance_reading.role_reset")}
      onPress={onReset}
    >
      <RotateCcw className="size-3.5" />
    </Button>
  );

  return (
    <div className={cn("min-w-0 space-y-2", className)}>
      <div className="flex flex-wrap items-center justify-between gap-2">
        {label ? <span className="text-sm text-foreground">{label}</span> : <span />}
        <SegmentedControl
          className="shrink-0"
          value={split ? "split" : "same"}
          onValueChange={(mode) => {
            if (mode === "split") {
              if (!split) onChange({ fontFamily: latin, fontFamilyCjk: latin });
            } else if (split) {
              // 切回同一字体：英文没选时沿用中文的选择，避免已选字体凭空丢失。
              onChange({ fontFamily: latin || cjk, fontFamilyCjk: undefined });
            }
          }}
          options={[
            { value: "same", label: t("appearance_reading.font_mode_same") },
            { value: "split", label: t("appearance_reading.font_mode_split") },
          ]}
        />
      </div>

      {!split ? (
        <div className="flex min-w-0 items-center gap-1.5">
          <Select
            className="min-w-0 flex-1"
            ariaLabel={ariaLabel ?? t("appearance_reading.role_prop_fontFamily")}
            placeholder={t("appearance_reading.role_select_font")}
            value={latin}
            onChange={(next) =>
              onChange({ fontFamily: next, fontFamilyCjk: undefined })
            }
            options={options}
          />
          {latin !== ""
            ? resetButton(() =>
                onChange({ fontFamily: "", fontFamilyCjk: undefined }),
              )
            : null}
        </div>
      ) : (
        <div className="space-y-1.5">
          <div className="flex min-w-0 items-center gap-1.5">
            <span className="w-14 shrink-0 text-xs text-muted-foreground">
              {t("appearance_reading.role_font_chinese")}
            </span>
            <Select
              className="min-w-0 flex-1"
              ariaLabel={t("appearance_reading.role_font_chinese")}
              placeholder={t("appearance_reading.role_select_font")}
              value={cjk}
              onChange={(next) =>
                onChange({ fontFamily: latin, fontFamilyCjk: next })
              }
              options={options}
            />
            {cjk !== ""
              ? resetButton(() =>
                  onChange({ fontFamily: latin, fontFamilyCjk: "" }),
                )
              : null}
          </div>
          <div className="flex min-w-0 items-center gap-1.5">
            <span className="w-14 shrink-0 text-xs text-muted-foreground">
              {t("appearance_reading.role_font_english")}
            </span>
            <Select
              className="min-w-0 flex-1"
              ariaLabel={t("appearance_reading.role_font_english")}
              placeholder={t("appearance_reading.role_select_font")}
              value={latin}
              onChange={(next) =>
                onChange({ fontFamily: next, fontFamilyCjk: cjk })
              }
              options={options}
            />
            {latin !== ""
              ? resetButton(() =>
                  onChange({ fontFamily: "", fontFamilyCjk: cjk }),
                )
              : null}
          </div>
        </div>
      )}
    </div>
  );
}