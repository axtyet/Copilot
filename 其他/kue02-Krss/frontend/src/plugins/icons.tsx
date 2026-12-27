import { PLUGIN_ICONS, type PluginIconName } from "./icon-names";

/**
 * 插件贡献的图标渲染：只认 `icon-names.ts` 里的白名单，未知名字返回 null。
 */
export type { PluginIconName };

export function PluginIcon({
  name,
  className,
  strokeWidth,
}: {
  /** 贡献项声明的图标名（`AreaContribution.Icon` / `RowAction.Icon` / `ModalSpec.Icon`，可空） */
  name?: string;
  className?: string;
  /** 线条粗细（宿主设置页图标用 1.75；缺省 = lucide 默认 2） */
  strokeWidth?: number;
}) {
  if (!name) return null;
  const Icon = PLUGIN_ICONS[name as PluginIconName];
  if (!Icon) return null;
  // 图标只是陪衬：文案才是语义，所以对读屏隐藏
  return <Icon className={className} strokeWidth={strokeWidth} aria-hidden="true" />;
}
