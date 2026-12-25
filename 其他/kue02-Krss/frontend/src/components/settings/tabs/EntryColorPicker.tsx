import { useEffect, useState } from "react";
import {
  Button,
  ColorArea,
  ColorField,
  ColorPicker,
  ColorSlider,
  ColorSwatch,
  ColorSwatchPicker,
  Label,
  parseColor,
} from "@heroui/react";
import { Shuffle } from "lucide-react";
import type { Color } from "react-aria-components";

/**
 * 通用的「正文颜色」取色器 —— 直接复用 `AccentColorPicker` 那套 HeroUI 官方取色面板
 * （顶部预设色块 → 取色区 → 色相条 + 随机按钮 → hex 输入框 → 底部「跟随默认」重置）。
 *
 * 与主题色面板的区别：
 * - 受控：值由父组件持有（`value` 为 hex 或空串），本组件不直接读写设置。
 * - 空串语义是「跟随默认」：此时触发器显示主题默认前景色（从 CSS 变量解析），
 *   底部有「跟随默认」ghost 按钮把它清回空串。
 * - 不手搓任何取色控件，全部用 `@heroui/react` 的 ColorPicker 系列。
 */

/** 空值（跟随默认）时用于展示的兜底色 —— 读不到 CSS 变量时用 */
const FALLBACK_DISPLAY = "#6b7280";

/** 正文颜色预设：一组中性文字色 + 几个主题色，首屏即可选到常用值 */
const PRESETS = [
  "#111827",
  "#1f2937",
  "#374151",
  "#6b7280",
  "#000000",
  "#ffffff",
  "#7c3aed",
  "#2563eb",
  "#059669",
  "#dc2626",
  "#ea580c",
  "#d97706",
];

/**
 * 把 CSS 颜色串解析成 hex。
 * 主题前景色是 oklch，RAC 的 `parseColor` 吃不了 oklch（会静默变黑），
 * 所以交给浏览器：写进 1×1 canvas 取像素，任何 CSS 颜色格式都能拿到真实 RGB。
 */
function resolveCssHex(cssColor: string): string {
  if (typeof document === "undefined") return FALLBACK_DISPLAY;
  const value = cssColor.trim();
  if (!value) return FALLBACK_DISPLAY;
  if (value.startsWith("#")) return value;
  try {
    if (typeof CSS !== "undefined" && !CSS.supports("color", value)) {
      return FALLBACK_DISPLAY;
    }
    const canvas = document.createElement("canvas");
    canvas.width = 1;
    canvas.height = 1;
    const ctx = canvas.getContext("2d");
    if (!ctx) return FALLBACK_DISPLAY;
    ctx.fillStyle = value;
    ctx.fillRect(0, 0, 1, 1);
    const data = ctx.getImageData(0, 0, 1, 1).data;
    const toHex = (channel: number | undefined) =>
      (channel ?? 0).toString(16).padStart(2, "0");
    return `#${toHex(data[0])}${toHex(data[1])}${toHex(data[2])}`;
  } catch {
    return FALLBACK_DISPLAY;
  }
}

/** 读一个 CSS 变量并归一成 hex（读不到回退 FALLBACK_DISPLAY） */
function readCssVarHex(varName: string): string {
  if (typeof window === "undefined") return FALLBACK_DISPLAY;
  const value = getComputedStyle(document.documentElement)
    .getPropertyValue(varName)
    .trim();
  return resolveCssHex(value || FALLBACK_DISPLAY);
}

interface EntryColorPickerProps {
  /** 当前值：hex 或空串（空 = 跟随默认） */
  value: string;
  /** 选色回调：hex；重置时传空串 */
  onChange: (hex: string) => void;
  /** 无障碍标签（如「正文字体颜色」） */
  label: string;
  /** 空值时触发器上显示的文字（如「跟随默认」） */
  followLabel: string;
  /** 底部「跟随默认」重置按钮文案 */
  resetLabel: string;
  /** 空值时触发器/面板的默认展示色取哪个 CSS 变量，缺省前景色 */
  fallbackVar?: string;
}

export function EntryColorPicker({
  value,
  onChange,
  label,
  followLabel,
  resetLabel,
  fallbackVar = "--foreground",
}: EntryColorPickerProps) {
  const [themeColor, setThemeColor] = useState<string>(() =>
    readCssVarHex(fallbackVar),
  );
  // 默认色随主题（明/暗）切换更新：盯住 <html> 的 style/class/data-theme。
  useEffect(() => {
    const root = document.documentElement;
    const sync = () => setThemeColor(readCssVarHex(fallbackVar));
    sync();
    if (typeof MutationObserver === "undefined") return;
    const observer = new MutationObserver(sync);
    observer.observe(root, {
      attributes: true,
      attributeFilter: ["style", "class", "data-theme"],
    });
    return () => observer.disconnect();
  }, [fallbackVar]);

  // 存 RAC 的 Color 对象避免拖动时 hex 回灌造成的抖动（同 AccentColorPicker）。
  const [draft, setDraft] = useState<Color | null>(null);
  const current: string | Color = draft ?? (value || themeColor);

  const applyColor = (color: Color) => {
    setDraft(color);
    onChange(color.toString("hex"));
  };

  const handleShuffle = () => {
    const hue = Math.floor(Math.random() * 360);
    const saturation = 55 + Math.floor(Math.random() * 35);
    const lightness = 40 + Math.floor(Math.random() * 20);
    applyColor(parseColor(`hsl(${hue}, ${saturation}%, ${lightness}%)`));
  };

  const handleReset = () => {
    setDraft(null);
    onChange("");
  };

  return (
    <div className="flex shrink-0 items-center gap-2">
      <ColorPicker value={current} onChange={applyColor}>
        <ColorPicker.Trigger>
          <ColorSwatch className="size-7 rounded-full border border-border/60" />
          {/*
            触发器是弹层锚点，宽度一变弹层就重新定位（第一次选色时「跟随默认」→ hex 那一下最明显）。
            所以两种状态都塞进同一个定宽容器（w-14 = 56px，「跟随默认」与 #000000 都放得下），锚点不动。
          */}
          <Label className="text-xs text-muted-foreground">
            <span className="inline-block w-14 truncate tabular-nums">
              {value || followLabel}
            </span>
          </Label>
        </ColorPicker.Trigger>
        <ColorPicker.Popover>
          <ColorSwatchPicker aria-label={label} size="xs" className="justify-center">
            {PRESETS.map((preset) => (
              <ColorSwatchPicker.Item key={preset} color={preset} aria-label={preset}>
                <ColorSwatchPicker.Swatch />
                <ColorSwatchPicker.Indicator />
              </ColorSwatchPicker.Item>
            ))}
          </ColorSwatchPicker>
          <ColorArea
            aria-label={label}
            colorSpace="hsb"
            xChannel="saturation"
            yChannel="brightness"
            className="max-w-full"
          >
            <ColorArea.Thumb />
          </ColorArea>
          <div className="flex w-full items-center gap-2">
            <ColorSlider
              aria-label={label}
              channel="hue"
              colorSpace="hsb"
              className="min-w-0 flex-1"
            >
              <ColorSlider.Track>
                <ColorSlider.Thumb />
              </ColorSlider.Track>
            </ColorSlider>
            <Button
              isIconOnly
              size="sm"
              variant="tertiary"
              className="size-8 min-w-8 shrink-0 rounded-full"
              aria-label={label}
              onPress={handleShuffle}
            >
              <Shuffle className="size-4" />
            </Button>
          </div>
          <ColorField aria-label={label} className="w-full">
            <ColorField.Group variant="secondary" fullWidth>
              <ColorField.Prefix>
                <ColorSwatch className="size-5 rounded-full" />
              </ColorField.Prefix>
              <ColorField.Input />
            </ColorField.Group>
          </ColorField>
          <Button
            size="sm"
            variant="ghost"
            fullWidth
            isDisabled={!value}
            onPress={handleReset}
          >
            {resetLabel}
          </Button>
        </ColorPicker.Popover>
      </ColorPicker>
    </div>
  );
}
