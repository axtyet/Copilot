import { useState } from "react";
import { Puzzle } from "lucide-react";
import { apiUrl } from "@/lib/server-url";

/** 宿主代理图标的地址前缀：已安装插件包内/外部图标 + 发现页市场图标。 */
const PLUGIN_ICON_PREFIXES = ["/api/plugin-icons/", "/api/plugins/market/icon/"];

/** 插件自带图标的地址前缀（由宿主解析并公开服务；本地文件与外部网址都走宿主代理）。 */
export function isPluginIconURL(icon?: string): icon is string {
  return Boolean(
    icon && PLUGIN_ICON_PREFIXES.some((p) => icon.startsWith(p)),
  );
}

/** 发现页市场图标的宿主代理地址（registry 的 iconUrl 由后端按需拉取缓存）。 */
export function marketPluginIconURL(id: string, source?: string): string {
  const base = `/api/plugins/market/icon/${encodeURIComponent(id)}`;
  const trimmed = source?.trim();
  return trimmed ? `${base}?source=${encodeURIComponent(trimmed)}` : base;
}

/**
 * 插件图标：有作者自带图标就显示它，没有、地址非法或加载失败统一回退 Puzzle 默认图标。
 * 不做「内置图标名」映射；旧 manifest 里遗留的 icon 名字符串（如 "youtube"）一律按默认图标处理。
 */
export function PluginLogo({
  icon,
  className,
  strokeWidth,
}: {
  icon?: string;
  className?: string;
  strokeWidth?: number;
}) {
  const [failedIcon, setFailedIcon] = useState<string>();
  const failed = icon !== undefined && failedIcon === icon;

  if (isPluginIconURL(icon) && !failed) {
    return (
      <img
        src={apiUrl(icon)}
        alt=""
        className={className}
        onError={() => setFailedIcon(icon)}
        aria-hidden="true"
      />
    );
  }
  return (
    <Puzzle
      className={className}
      strokeWidth={strokeWidth}
      aria-hidden="true"
    />
  );
}