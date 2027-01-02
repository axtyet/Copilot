import {
  useLayoutEffect,
  useMemo,
  useRef,
  type CSSProperties,
  type ReactElement,
  type ReactNode,
} from "react";
import { createPortal } from "react-dom";
import { useVideoPlayerStore } from "@/stores/video-player-store";
import {
  EntryVideoContext,
  useEntryVideoHost,
} from "@/components/ui/entry-video-context";
import {
  VideoScrollRootContext,
  useVideoScrollRoot,
} from "@/components/ui/video-scroll-root-context";
import {
  acquireHostSlot,
  getStageEntry,
  reclaimHostSlot,
  releaseHostSlot,
  setStageEntryActive,
  updateHostSlot,
  useVideoStageStore,
} from "./video-stage-registry";
import {
  VideoStageContext,
  VideoStageSlotContext,
  useVideoStageAvailable,
  type VideoStageSlotApi,
} from "./video-stage-hooks";

function VideoStageHost() {
  const entries = useVideoStageStore((s) => s.entries);
  return (
    <>
      {entries.map((entry) =>
        createPortal(entry.element, entry.container, entry.key),
      )}
    </>
  );
}

/**
 * 全局常驻视频舞台：所有 `VideoStageSlot` 的播放器 React 子树都在这里用 portal 渲染，
 * 切换详情 / 小窗时只搬容器 DOM，不卸载播放器。
 */
export function VideoStageProvider({ children }: { children: ReactNode }) {
  return (
    <VideoStageContext.Provider value={true}>
      {children}
      <VideoStageHost />
    </VideoStageContext.Provider>
  );
}

export interface VideoStageSlotProps {
  /** 逻辑键：同一视频在不同宿主间恢复挂载时沿用，才能认领同一播放器实例 */
  slotKey: string;
  entryId: string;
  /** 宿主槽位外层样式 */
  className?: string;
  style?: CSSProperties;
  dataSlot?: string;
  testId?: string;
  active?: boolean;
  children: ReactElement;
}

function SlotFallback({ className, style, dataSlot, testId, children }: VideoStageSlotProps) {
  return (
    <div
      data-slot={dataSlot}
      data-testid={testId}
      className={className}
      style={style}
    >
      {children}
    </div>
  );
}

function StageSlotRuntime({
  slotKey,
  entryId,
  className,
  style,
  dataSlot,
  testId,
  active,
  children,
}: VideoStageSlotProps) {
  const slotRef = useRef<HTMLDivElement | null>(null);
  const elementRef = useRef<ReactElement | null>(null);
  const activeRef = useRef<boolean | undefined>(undefined);
  const api = useMemo<VideoStageSlotApi>(
    () => ({
      key: slotKey,
      setActive: (next: boolean) => setStageEntryActive(slotKey, next),
      getHostSlot: () => slotRef.current,
    }),
    [slotKey],
  );

  // portal 渲染在全局舞台宿主下，会丢掉槽位原位置上的 React Context；
  // 这里把内嵌视频依赖的两个上下文（所属条目宿主、列表滚动根）显式带过去，
  // 保证被搬进舞台的正文内嵌播放器仍能正常 attach / 观察可视范围。
  const entryVideoHost = useEntryVideoHost();
  const videoScrollRoot = useVideoScrollRoot();

  const element = useMemo(
    () => (
      <VideoStageSlotContext.Provider value={api}>
        <EntryVideoContext.Provider value={entryVideoHost}>
          <VideoScrollRootContext.Provider value={videoScrollRoot}>
            {children}
          </VideoScrollRootContext.Provider>
        </EntryVideoContext.Provider>
      </VideoStageSlotContext.Provider>
    ),
    [api, entryVideoHost, videoScrollRoot, children],
  );

  // 每次渲染同步最新 portal 内容（props 更新不重挂组件）；先于下面的挂载 effect 执行，
  // 保证挂载当次拿到的就是本轮元素。
  useLayoutEffect(() => {
    elementRef.current = element;
    activeRef.current = active;
    updateHostSlot(slotKey, element, active);
  }, [slotKey, element, active]);

  const slotPresent = useVideoStageStore((s) =>
    s.entries.some((e) => e.key === slotKey),
  );
  const mountedRef = useRef(false);

  // 槽位挂载 / 条目变化：创建或认领舞台条目，把 portal 容器挂到本槽位
  useLayoutEffect(() => {
    const slot = slotRef.current;
    const currentElement = elementRef.current;
    if (!slot || !currentElement) return;
    mountedRef.current = true;
    acquireHostSlot({
      key: slotKey,
      entryId,
      element: currentElement,
      slot,
      active: activeRef.current,
    });
    return () => {
      mountedRef.current = false;
      releaseHostSlot(slotKey, slot);
    };
  }, [slotKey, entryId]);

  // 条目被 GC 回收（例如详情关闭时同条目另一个槽位释放）后，仍在挂载的槽位要能
  // 重新认领出舞台条目，否则容器与播放器会永久消失。
  useLayoutEffect(() => {
    if (!mountedRef.current || slotPresent) return;
    if (getStageEntry(slotKey)) return;
    const slot = slotRef.current;
    const currentElement = elementRef.current;
    if (!slot || !currentElement) return;
    acquireHostSlot({
      key: slotKey,
      entryId,
      element: currentElement,
      slot,
      active: activeRef.current,
    });
  }, [slotKey, entryId, slotPresent]);

  const floating = useVideoPlayerStore((s) => s.floating);
  const sessionEntryId = useVideoPlayerStore((s) => s.session?.entryId ?? null);

  // 小窗关闭 / 交回宿主后，把容器从停放层或小窗槽位搬回本宿主槽位（带回滑 FLIP）
  useLayoutEffect(() => {
    reclaimHostSlot(slotKey, slotRef.current, floating, sessionEntryId);
  }, [slotKey, floating, sessionEntryId]);

  return (
    <div
      ref={slotRef}
      data-slot={dataSlot}
      data-testid={testId}
      data-video-stage-slot="host"
      className={className}
      style={style}
    />
  );
}

/**
 * 视频舞台槽位：把 `children`（播放器子树）交给全局舞台常驻渲染，
 * 本组件只负责在宿主 DOM 里留一个占位槽位并搬运容器节点。
 */
export function VideoStageSlot(props: VideoStageSlotProps) {
  const available = useVideoStageAvailable();
  if (!available) return <SlotFallback {...props} />;
  return <StageSlotRuntime {...props} />;
}