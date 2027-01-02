import {
  createContext,
  useContext,
  useState,
  type ReactNode,
} from "react";
import { PLUGIN_ICONS, type PluginIconName } from "./icon-names";
import { apiUrl } from "@/lib/server-url";
import { resolvePluginIcon } from "./plugin-icon-resolve";

/**
 * 插件贡献的图标渲染：
 *  - 内置 lucide 名（白名单）→ 渲染 SVG；
 *  - 插件包内相对路径（如 `icons/bilibili.svg`）→ 渲染 `<img>`，加载失败隐藏；
 *  - 未知名 / 非法路径 / 缺插件 id / 图片加载失败 → 回退为空（不渲染破损图、不崩）。
 *
 * 所属插件 id 可经 `pluginId` prop 显式传入，也可由 `PluginIconProvider` 沿上下文下发；
 * 组件树 / 声明式面板等内嵌渲染点靠上下文拿到 pluginId，不必层层透传。
 */

export type { PluginIconName };

const PluginIconIdContext = createContext<string | undefined>(undefined);

export function PluginIconProvider({
  pluginId,
  children,
}: {
  pluginId?: string;
  children: ReactNode;
}) {
  return (
    <PluginIconIdContext.Provider value={pluginId}>
      {children}
    </PluginIconIdContext.Provider>
  );
}

/** 包内资产图标：`onError` 后整图隐藏（回退为空，不画破损图）。 */
function AssetPluginIcon({ url, className }: { url: string; className?: string }) {
  const [failed, setFailed] = useState(false);
  if (failed) return null;
  return (
    <img
      src={apiUrl(url)}
      className={className}
      aria-hidden="true"
      draggable={false}
      onError={() => setFailed(true)}
      alt=""
    />
  );
}

export function PluginIcon({
  name,
  pluginId,
  className,
  strokeWidth,
}: {
  /** 贡献项声明的图标名 / 包内相对路径（`AreaContribution.Icon` / `RowAction.Icon` / `ModalSpec.Icon`，可空） */
  name?: string;
  /** 所属插件 id；包内资产图标必需，缺省读上下文 */
  pluginId?: string;
  className?: string;
  /** 线条粗细（宿主设置页图标用 1.75；缺省 = lucide 默认 2） */
  strokeWidth?: number;
}) {
  const contextPluginId = useContext(PluginIconIdContext);
  const resolved = resolvePluginIcon(name, pluginId ?? contextPluginId);

  if (resolved.kind === "none") return null;

  if (resolved.kind === "asset") {
    return <AssetPluginIcon url={resolved.url} className={className} />;
  }

  const Icon = PLUGIN_ICONS[resolved.name];
  if (!Icon) return null;
  // 图标只是陪衬：文案才是语义，所以对读屏隐藏
  return <Icon className={className} strokeWidth={strokeWidth} aria-hidden="true" />;
}
