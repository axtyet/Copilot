import { cn } from "@/lib/utils";
import { Sparkles } from "lucide-react";
import { useEntryBriefStore } from "@/stores/entry-brief-store";

interface EntryBriefLineProps {
  entryId: string;
  /** 已读条目跟随卡片降一档文字色（与标题/摘要的已读处理一致） */
  dimmed?: boolean;
  className?: string;
}

/**
 * 条目页（列表卡片）专用的一行「一句话摘要」。
 *
 * 只在列表里渲染（正文页不挂）：就绪显示一句话；客户端已发请求但还在生成时
 * 占一行与最终文字同高的淡骨架（避免生成完成后卡片高度二次跳动）；未请求 /
 * 失败 / 关闭功能时直接不渲染，不占位、不弹错。
 *
 * 视觉上只用「sparkle 图标 + 小字」做区分，不加底框、不做左侧色条，
 * 避免社交媒体列表本身元素已经很多时再叠一块噪声；**不截断**，按可用宽度
 * 自然换行把整句话显示完（桌面与移动端一致，不需要悬浮或点击）。
 */
export function EntryBriefLine({
  entryId,
  dimmed = false,
  className,
}: EntryBriefLineProps) {
  const featureEnabled = useEntryBriefStore((state) => state.featureEnabled);
  const item = useEntryBriefStore((state) => state.items[entryId]);
  const pending = useEntryBriefStore((state) =>
    Boolean(state.pending[entryId]),
  );

  if (!featureEnabled) return null;

  // 重写期间 pending 优先于旧内容：先显示同高骨架，失败时清掉 pending 会恢复旧句子。
  if (pending) {
    return (
      <div
        aria-hidden="true"
        data-entry-brief-pending=""
        className={cn("mt-1.5 flex items-center gap-1.5", className)}
      >
        <Sparkles className="size-3.5 shrink-0 text-primary/30" />
        <span className="h-[13px] w-2/3 max-w-[28rem] animate-pulse rounded bg-muted/70" />
      </div>
    );
  }

  if (item?.status === "ready" && item.brief) {
    return (
      <div
        data-entry-brief=""
        className={cn(
          "mt-1.5 flex items-start gap-1.5 text-[13px] font-medium leading-[1.5] animate-in fade-in-0 duration-150",
          dimmed ? "text-muted-foreground" : "text-foreground/85",
          className,
        )}
      >
        <Sparkles
          className="mt-[3px] size-3.5 shrink-0 text-primary/80"
          aria-hidden="true"
        />
        <span className="min-w-0 flex-1 wrap-anywhere whitespace-normal">
          {item.brief}
        </span>
      </div>
    );
  }

  return null;
}