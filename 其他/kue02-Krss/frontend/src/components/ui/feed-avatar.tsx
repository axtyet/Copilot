import { useState } from "react";
import { cn } from "@/lib/utils";
import { apiUrl } from "@/lib/server-url";
import { FeedIcon } from "./feed-icon";

interface FeedAvatarProps {
  /** 后端抓下来的图标文件名（`/icons/<iconPath>`）；没有就退成通用 RSS 图标 */
  iconPath?: string;
  /**
   * 直接给完整路径（打包进前端的示例图标，如 `/preview-icons/…`）—— 给了就优先用它，不再拼 `/icons/`。
   * 走同一个入口是为了不散出第二套「img + 失败兜底」的实现（这套逻辑项目里已经收口在这里一次）。
   */
  src?: string;
  /** 边长（px）。显式给 width/height 是为了让浏览器提前知道尺寸，避免图片到时撑动布局 */
  size?: number;
  /** 圆角风格：订阅行是圆角小方块，社交流是圆形头像 */
  rounded?: "square" | "circle";
  className?: string;
  alt?: string;
  /** 可选 referrer 策略（第三方头像可传 `no-referrer`，避免暴露宿主来源）。 */
  referrerPolicy?: React.HTMLAttributeReferrerPolicy;
}

/**
 * 订阅头像 —— 有抓到的 favicon 就显示它，加载失败或没有就退成通用 RSS 图标。
 *
 * 抽出来是因为「`<img src={/icons/${iconPath}}>` + 失败兜底」这套逻辑在项目里已经出现 5 处
 * （侧栏订阅行、订阅设置、条目卡片、图片查看器、图片瀑布流），每处都自己写一遍必然出现
 * 「有的地方 lazy、有的地方没尺寸」这种漂移。新代码统一走这里；老代码按需迁移。
 */
export function FeedAvatar({
  iconPath,
  src,
  size = 20,
  rounded = "square",
  className,
  alt = "",
  referrerPolicy,
}: FeedAvatarProps) {
  const [failed, setFailed] = useState(false);
  /**
   * 小方块那档的圆角由 `<html>` 上的 `--ui-icon-radius` 决定（外观 → 形状 → 圆角基准，跟随基准；
   * 默认基准 8px，兜底同值）。
   * 圆形那档（社交流头像）保持 `rounded-full` 不受设置影响 —— 它是「形状」不是「圆角」。
   */
  const isCircle = rounded === "circle";
  const radius = isCircle ? "rounded-full" : "";
  const resolved = src ?? (iconPath ? apiUrl(`/icons/${iconPath}`) : null);

  if (resolved && !failed) {
    return (
      <img
        src={resolved}
        alt={alt}
        width={size}
        height={size}
        loading="lazy"
        decoding="async"
        referrerPolicy={referrerPolicy}
        onError={() => setFailed(true)}
        data-slot="feed-avatar"
        className={cn("shrink-0 object-contain", radius, className)}
        style={{
          width: size,
          height: size,
          ...(isCircle ? null : { borderRadius: "var(--ui-icon-radius, 8px)" }),
        }}
      />
    );
  }

  return (
    <FeedIcon
      className={cn("shrink-0 text-muted-foreground", radius, className)}
      style={{
        width: size,
        height: size,
        ...(isCircle ? null : { borderRadius: "var(--ui-icon-radius, 8px)" }),
      }}
    />
  );
}
