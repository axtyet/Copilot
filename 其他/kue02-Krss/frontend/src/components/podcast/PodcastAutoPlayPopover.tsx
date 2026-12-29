import { useState } from "react";
import { useTranslation } from "react-i18next";
import {
  Button,
  Popover,
  ToggleButton,
  ToggleButtonGroup,
} from "@heroui/react";
import {
  ChevronDown,
  ChevronUp,
  CircleSlash,
  ListMusic,
  ListOrdered,
  Shuffle,
  X,
} from "lucide-react";
import { cn } from "@/lib/utils";
import { HeadphonesIcon } from "@/components/ui/icons";
import { useAuthedImageUrl } from "@/lib/use-authed-image";
import {
  usePodcastPlayerStore,
  type PodcastAutoPlayMode,
} from "@/stores/podcast-player-store";

interface PodcastAutoPlayPopoverProps {
  /** 迷你播放条用：窄屏只显示图标，省出标题空间 */
  compact?: boolean;
  className?: string;
}

const MODE_META: {
  id: PodcastAutoPlayMode;
  icon: typeof Shuffle;
  labelKey: string;
  descKey: string;
}[] = [
  {
    id: "off",
    icon: CircleSlash,
    labelKey: "podcast.autoplay_off",
    descKey: "podcast.autoplay_off_desc",
  },
  {
    id: "sequential",
    icon: ListOrdered,
    labelKey: "podcast.autoplay_sequential",
    descKey: "podcast.autoplay_sequential_desc",
  },
  {
    id: "random",
    icon: Shuffle,
    labelKey: "podcast.autoplay_random",
    descKey: "podcast.autoplay_random_desc",
  },
  {
    id: "queue",
    icon: ListMusic,
    labelKey: "podcast.autoplay_queue",
    descKey: "podcast.autoplay_queue_desc",
  },
];

/** 队列封面：走统一鉴权/并发调度，不直连代理地址 */
function QueueCover({ coverUrl }: { coverUrl?: string }) {
  const authed = useAuthedImageUrl(coverUrl);
  if (!authed) {
    return <HeadphonesIcon className="size-4 text-muted-foreground/50" />;
  }
  return (
    <img
      src={authed}
      alt=""
      className="size-full object-cover"
      loading="lazy"
    />
  );
}

/**
 * 自动续播设置 + 播放队列（issue #13 续播增强）：
 * 迷你播放条 / 详情播放器共用的入口。模式与队列持久化在 store。
 */
export function PodcastAutoPlayPopover({
  compact = false,
  className,
}: PodcastAutoPlayPopoverProps) {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);

  const mode = usePodcastPlayerStore((s) => s.autoPlayMode);
  const queue = usePodcastPlayerStore((s) => s.queue);
  const setAutoPlayMode = usePodcastPlayerStore((s) => s.setAutoPlayMode);
  const moveQueueItem = usePodcastPlayerStore((s) => s.moveQueueItem);
  const removeFromQueue = usePodcastPlayerStore((s) => s.removeFromQueue);
  const clearQueue = usePodcastPlayerStore((s) => s.clearQueue);
  const playQueueItem = usePodcastPlayerStore((s) => s.playQueueItem);

  const activeMeta = MODE_META.find((item) => item.id === mode) ?? MODE_META[1]!;
  const ActiveIcon = activeMeta.icon;
  const activeLabel = t(activeMeta.labelKey);

  return (
    <Popover.Root isOpen={open} onOpenChange={setOpen}>
      <Popover.Trigger>
        <Button
          size="sm"
          variant={mode === "off" ? "ghost" : "secondary"}
          aria-label={t("podcast.autoplay_trigger", { mode: activeLabel })}
          className={cn(
            "h-8 shrink-0 gap-1.5 rounded-full px-2.5 text-xs",
            mode === "off" && "text-muted-foreground",
            className,
          )}
        >
          <ActiveIcon className="size-4" />
          <span className={cn(compact && "hidden sm:inline")}>
            {activeLabel}
          </span>
          {queue.length > 0 && (
            <span className="rounded-full bg-primary/10 px-1.5 text-[10px] font-semibold tabular-nums text-primary">
              {queue.length}
            </span>
          )}
        </Button>
      </Popover.Trigger>

      <Popover.Content
        placement="top end"
        className="w-[23rem] max-w-[calc(100vw-1.5rem)] p-0"
      >
        <div className="border-b border-border/60 px-3 pb-2.5 pt-3">
          <div className="text-sm font-semibold text-foreground">
            {t("podcast.autoplay")}
          </div>
          <ToggleButtonGroup
            selectionMode="single"
            size="sm"
            className="mt-2.5 grid w-full grid-cols-4 gap-1.5"
            selectedKeys={[mode]}
            onSelectionChange={(keys) => {
              const next = [...keys][0];
              if (next) setAutoPlayMode(next as PodcastAutoPlayMode);
            }}
          >
            {MODE_META.map((item) => {
              const Icon = item.icon;
              return (
                <ToggleButton
                  key={item.id}
                  id={item.id}
                  aria-label={t(item.labelKey)}
                  className="h-auto min-h-[54px] w-full flex-col gap-1 px-1 py-2"
                >
                  <Icon className="size-4" />
                  <span className="text-[11px] leading-none">
                    {t(item.labelKey)}
                  </span>
                </ToggleButton>
              );
            })}
          </ToggleButtonGroup>
          <div className="mt-2 text-[11px] leading-relaxed text-muted-foreground">
            {t(activeMeta.descKey)}
          </div>
        </div>

        <div>
          <div className="flex items-center justify-between px-3 pb-1.5 pt-2.5">
            <span className="flex items-center gap-1.5 text-xs font-semibold text-foreground">
              <ListMusic className="size-3.5" />
              {t("podcast.queue_title")}
              <span className="font-normal tabular-nums text-muted-foreground">
                ({queue.length})
              </span>
            </span>
            {queue.length > 0 && (
              <Button
                size="sm"
                variant="ghost"
                className="h-6 rounded-md px-1.5 text-[11px] text-muted-foreground"
                onPress={clearQueue}
              >
                {t("podcast.clear_queue")}
              </Button>
            )}
          </div>

          <div className="max-h-[min(42vh,16rem)] overflow-y-auto px-1.5 pb-2">
            {queue.length === 0 ? (
              <p className="px-2 py-5 text-center text-xs leading-relaxed text-muted-foreground">
                {t("podcast.queue_empty")}
              </p>
            ) : (
              queue.map((item, index) => (
                <div
                  key={item.entryId}
                  data-testid="podcast-queue-item"
                  className="group flex items-center gap-2 rounded-lg px-1.5 py-1.5 transition-colors hover:bg-secondary/60"
                >
                  <span className="w-4 shrink-0 text-center text-[10px] tabular-nums text-muted-foreground">
                    {index + 1}
                  </span>
                  <span className="flex size-8 shrink-0 items-center justify-center overflow-hidden rounded-md bg-secondary">
                    <QueueCover coverUrl={item.coverUrl} />
                  </span>
                  <button
                    type="button"
                    onClick={() => {
                      setOpen(false);
                      playQueueItem(item.entryId);
                    }}
                    title={t("podcast.queue_play_now")}
                    className="min-w-0 flex-1 text-left"
                  >
                    <span className="block truncate text-xs font-medium text-foreground transition-colors group-hover:text-primary">
                      {item.title}
                    </span>
                    <span className="mt-0.5 block truncate text-[10px] text-muted-foreground">
                      {item.feedTitle}
                    </span>
                  </button>
                  <div className="flex shrink-0 items-center gap-0.5">
                    <Button
                      isIconOnly
                      size="sm"
                      variant="ghost"
                      aria-label={t("podcast.move_up")}
                      isDisabled={index === 0}
                      className="size-7 min-w-7 rounded-full text-muted-foreground"
                      onPress={() => moveQueueItem(item.entryId, -1)}
                    >
                      <ChevronUp className="size-3.5" />
                    </Button>
                    <Button
                      isIconOnly
                      size="sm"
                      variant="ghost"
                      aria-label={t("podcast.move_down")}
                      isDisabled={index === queue.length - 1}
                      className="size-7 min-w-7 rounded-full text-muted-foreground"
                      onPress={() => moveQueueItem(item.entryId, 1)}
                    >
                      <ChevronDown className="size-3.5" />
                    </Button>
                    <Button
                      isIconOnly
                      size="sm"
                      variant="ghost"
                      aria-label={t("podcast.remove_from_queue")}
                      className="size-7 min-w-7 rounded-full text-muted-foreground"
                      onPress={() => removeFromQueue(item.entryId)}
                    >
                      <X className="size-3.5" />
                    </Button>
                  </div>
                </div>
              ))
            )}
          </div>
        </div>
      </Popover.Content>
    </Popover.Root>
  );
}
