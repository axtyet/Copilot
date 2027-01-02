import * as React from "react";
import { useState, useEffect, useRef } from "react";
import { useTranslation } from "react-i18next";
import { Dialog, DialogContent, DialogTitle } from "@/components/ui/dialog";
import { SettingsSidebar } from "./SettingsSidebar";
import { UnsavedSettingsDialog } from "./UnsavedSettingsDialog";
import {
  clearDirtySettings,
  getDirtySettings,
  useDirtySettings,
} from "@/stores/settings-dirty-store";
import { GeneralSettings } from "./tabs/GeneralSettings";
import { AppearanceSettings } from "./tabs/AppearanceSettings";
import { AboutDataSettings } from "./tabs/AboutDataSettings";
import { FeedsFoldersSettings } from "./tabs/FeedsFoldersSettings";
import { AISettings } from "./tabs/AISettings";
import { PluginsSettings } from "./tabs/PluginsSettings";
import { AutomationSettings } from "./tabs/AutomationSettings";
import { CredentialsSettings } from "./tabs/CredentialsSettings";
import { NetworkSettings } from "./tabs/NetworkSettings";
import { AdvancedSettings } from "./tabs/AdvancedSettings";
import { RecommendSettings } from "./tabs/RecommendSettings";
import { cn } from "@/lib/utils";
import { HostSelect } from "@/plugins/HostSelect";
import { useIsMobile } from "@/hooks/useIsMobile";
import { useDraggableDialog } from "@/hooks/useDraggableDialog";
import { useTabEscapeFromDialog } from "@/hooks/useTabEscapeFromDialog";
import { GripVertical } from "lucide-react";
import { useFilterEditorStore } from "@/stores/filter-editor-store";
import { useSettingsModalStore } from "@/stores/settings-modal-store";
import { useUpdateCheckStore } from "@/stores/update-check-store";

export type SettingsTab =
  | "general"
  | "network"
  | "appearance"
  | "ai"
  | "plugins"
  | "about-data"
  | "feeds-folders"
  | "automation"
  | "credentials"
  | "advanced"
  | "recommend-tags";

/** 「订阅与文件夹」合并页的两个分段 */
export type FeedsFoldersSegment = "feeds" | "folders";

/**
 * 深链入口：旧的 `feeds` / `folders` 标签已并入 `feeds-folders`；
 * 旧的 `data` / `about` 标签已并入 `about-data`。
 * 调用方（含旧测试/旧入口）仍可传旧值，解析到对应的合并页。
 */
export type SettingsTabDeepLink =
  | SettingsTab
  | "feeds"
  | "folders"
  | "data"
  | "about";

export function resolveSettingsTabDeepLink(tab: SettingsTabDeepLink): {
  tab: SettingsTab;
  segment?: FeedsFoldersSegment;
} {
  if (tab === "feeds") return { tab: "feeds-folders", segment: "feeds" };
  if (tab === "folders") return { tab: "feeds-folders", segment: "folders" };
  if (tab === "data" || tab === "about") return { tab: "about-data" };
  return { tab };
}

/** 侧栏分组：偏好 / 内容 / 系统，组内顺序即视觉顺序。 */
export interface SettingsTabGroup {
  id: "preferences" | "content" | "system";
  labelKey: string;
  tabs: SettingsTab[];
}

export const SETTINGS_TAB_GROUPS: SettingsTabGroup[] = [
  {
    id: "preferences",
    labelKey: "settings.nav_group_preferences",
    tabs: ["appearance", "general", "ai"],
  },
  {
    id: "content",
    labelKey: "settings.nav_group_content",
    tabs: ["feeds-folders", "recommend-tags", "automation", "plugins", "credentials"],
  },
  {
    id: "system",
    labelKey: "settings.nav_group_system",
    tabs: ["network", "advanced", "about-data"],
  },
];

/**
 * 设置标签的显示顺序 —— 由 `SETTINGS_TAB_GROUPS` 按组 flatten 得到，
 * 侧栏与移动端下拉共用这一份顺序，避免两处漂移。
 */
export const SETTINGS_TAB_ORDER: SettingsTab[] = SETTINGS_TAB_GROUPS.flatMap(
  (group) => group.tabs,
);

/** 每个标签对应的文案键（侧栏与下拉共用） */
export const SETTINGS_TAB_LABEL_KEYS: Record<SettingsTab, string> = {
  general: "settings.general",
  network: "settings.network",
  appearance: "settings.appearance",
  ai: "settings.ai",
  plugins: "plugins.title",
  credentials: "settings.credentials",
  "about-data": "settings.about_data",
  "feeds-folders": "settings.subscriptions_and_folders",
  automation: "automation.title",
  advanced: "settings.advanced",
  "recommend-tags": "settings.recommend_tags",
};

interface SettingsModalProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

export function SettingsModal({ open, onOpenChange }: SettingsModalProps) {
  const { t } = useTranslation();
  const [activeTab, setActiveTab] = useState<SettingsTab>("general");
  const [feedsFoldersSegment, setFeedsFoldersSegment] =
    useState<FeedsFoldersSegment>("feeds");
  const consumeInitialTab = useSettingsModalStore((state) => state.consumeInitialTab);
  const isMobile = useIsMobile();
  /**
   * 从设置里打开的抽屉/弹层（目前是规则·视图编辑器）被 RootPortal 挂到 body 上，
   * 相对 Radix Dialog 是**兄弟节点**，于是 Radix 把「点抽屉里的东西」判成「点到了外面」，
   * 顺手把设置一起关掉 —— 用户要的是「抽屉关了，我还留在设置里」。
   * 所以只要子浮层开着，就不让设置因外部交互而关闭（点遮罩仍会关掉子浮层本身）。
   */
  const childOverlayOpen = useFilterEditorStore((state) => state.open);
  const guardOutsideDismiss = React.useCallback(
    (event: { preventDefault: () => void }) => {
      if (childOverlayOpen) event.preventDefault();
    },
    [childOverlayOpen],
  );
  /**
   * 同理还有 Esc：Radix 的 Escape 处理器只认自己的浮层栈，抽屉不在里面，
   * 于是按一次 Esc 会既关抽屉又关设置 —— 设置里打开的抽屉按 Esc 只该关抽屉。
   *
   * 设置页内的 HeroUI AlertDialog（如清理缓存弹层）同样 portal 到 body，
   * 且 Radix 的 document capture 监听先于 React Aria 的弹层键盘处理触发；
   * 检测到有 alertdialog 开着时也拦住设置窗，让 Esc 只由弹层自己消费。
   */
  const guardEscape = React.useCallback(
    (event: KeyboardEvent) => {
      const hasAlertDialog =
        typeof document !== "undefined" &&
        document.querySelector('[role="alertdialog"]') !== null;
      // 声明式插件表单等宿主 react-aria 弹层（HeroUI Popover 组合下拉）也 portal 到 body；
      // 它开着时 Esc 只关这一层，不能连带把设置窗一起关掉。
      const hasAriaDialog =
        typeof document !== "undefined" &&
        document.querySelector('[role="dialog"][data-rac]') !== null;
      if (childOverlayOpen || hasAlertDialog || hasAriaDialog) event.preventDefault();
    },
    [childOverlayOpen],
  );
  /**
   * 1124（用户：「设置页面可以被拖动到窗口外，这样一些设置可以直接看到效果」）：
   * 桌面这版改成**非模态浮窗** —— 背后界面可以照常点、照常滚动，改主题/字号时眼睛不用来回切。
   * 代价是「点外面就关」这条不能留：非模态下 Radix 仍会在 pointerdown/focusin 落到层外时
   * 调 `onDismiss`（`DismissableLayer` 源码里 `if (!event.defaultPrevented) onDismiss?.()`），
   * 所以这里无条件拦掉，关窗只认标题栏的 X 和 Esc。
   */
  const blockOutsideDismiss = React.useCallback(
    (event: { preventDefault: () => void }) => {
      event.preventDefault();
    },
    [],
  );
  /**
   * iOS Safari：点弹窗里的按钮时键盘收起，焦点会落回 body，Radix 把这次 focusin
   * 判成「点到层外」并把窗关掉（用户看到的就是「点一下、跳一下、窗没了」）。
   * 焦点离开层外一律不算关闭理由；关窗仍只认 X / Esc /（桌面）点外面。
   */
  const preventFocusOutside = React.useCallback(
    (event: { preventDefault: () => void }) => {
      event.preventDefault();
    },
    [],
  );

  /**
   * 12-7：表单型设置页（AI / 网络 / 通知 / RSSHub / 通用里的 UA / 资料）改完是「点保存才写库」，
   * 所以切页或关设置之前要先问一句。即时型（开关/数量）的页不登记，不受影响。
   */
  const dirtyEntries = useDirtySettings();
  const [pendingLeave, setPendingLeave] = React.useState<(() => void) | null>(null);
  const [leaving, setLeaving] = React.useState(false);

  /**
   * 23-3：设置窗口可拖动（「边看边改」——拖开一点就能看到背后的界面）。
   * HeroUI v3 的 `Modal` 没有原生拖动（官方 API 表里只有 backdrop 变体 / 关闭行为 / 尺寸 / 位置），
   * 所以照组件库 `Drawer` 那套 pointer 手势自己搬一份，见 `useDraggableDialog`。
   * 只有桌面这版是窗口（移动端是全屏 Sheet，没有可拖的余地）。
   * 1124：夹紧范围从「整窗留在视口内」放宽到「拖动把手留一块在视口内」，可以整窗拖出屏幕。
   */
  const drag = useDraggableDialog(open);
  /**
   * 1124：非模态后焦点不再被关在窗里是对的，但 Radix 的 `FocusScope` 写死了 `loop: true`，
   * Tab 到最后一个元素仍会绕回第一个（审查实测 120 次 Tab 出不去）。
   * 到边界时把焦点交给窗外 —— 见 `@/hooks/useTabEscapeFromDialog`。
   */
  useTabEscapeFromDialog(drag.dialogNodeRef, open && !isMobile);

  const tryLeave = React.useCallback((action: () => void) => {
    if (getDirtySettings().length > 0) {
      setPendingLeave(() => action);
      return;
    }
    action();
  }, []);

  const handleSaveAndLeave = React.useCallback(async () => {
    const entries = getDirtySettings();
    setLeaving(true);
    let savedOk: boolean;
    try {
      const results = await Promise.all(
        entries.map((entry) => entry.save?.()),
      );
      savedOk = results.every((result) => result !== false);
    } catch {
      savedOk = false;
    } finally {
      setLeaving(false);
    }
    // 任一设置页保存失败（如 AI 行内草稿校验不通过）：不关闭设置、不清脏标记，
    // 留在设置页让用户修改；提示由对应页自己展示。
    if (!savedOk) {
      setPendingLeave(null);
      return;
    }
    clearDirtySettings();
    const action = pendingLeave;
    setPendingLeave(null);
    action?.();
  }, [pendingLeave]);

  const handleDiscard = React.useCallback(() => {
    clearDirtySettings();
    const action = pendingLeave;
    setPendingLeave(null);
    action?.();
  }, [pendingLeave]);

  const unsavedDialog = (
    <UnsavedSettingsDialog
      open={pendingLeave !== null}
      labels={dirtyEntries.map((entry) => entry.label)}
      canSave={dirtyEntries.some((entry) => !!entry.save)}
      busy={leaving}
      onSaveAndLeave={handleSaveAndLeave}
      onDiscard={handleDiscard}
      onStay={() => setPendingLeave(null)}
    />
  );

  // Reset to general when modal opens —— 除非调用方指定了落点页
  // （右下角的版本更新提示点「查看更新内容」要直接进「关于」）。
  // initialTab 是一次性指令，读到就消费掉，免得下次手动打开又跳走。
  // 设置**已经开着**时收到的落点指令也要生效：桌面设置窗是非模态的，
  // 右下角提示盖在它上面且可点，这时只 set({open:true}) 不会触发变化。
  const initialTab = useSettingsModalStore((state) => state.initialTab);
  const wasOpenRef = useRef(false);
  useEffect(() => {
    if (!open) {
      wasOpenRef.current = false;
      // 关掉设置就收起版本详情弹窗：它的开关在 store 里（右下角提示也要能打开它），
      // 不在这里收，下次进「关于」页弹窗会自己弹出来，用户以为是自己点的。
      useUpdateCheckStore.getState().setDetailOpen(false);
      return;
    }
    const requested = consumeInitialTab();
    if (requested !== null) {
      const resolved = resolveSettingsTabDeepLink(requested);
      setActiveTab(resolved.tab);
      if (resolved.segment) setFeedsFoldersSegment(resolved.segment);
    } else if (!wasOpenRef.current) {
      setActiveTab("general");
    }
    wasOpenRef.current = true;
  }, [open, initialTab, consumeInitialTab]);

  const renderContent = () => {
    switch (activeTab) {
      case "general":
        return <GeneralSettings />;
      case "network":
        return <NetworkSettings />;
      case "appearance":
        return <AppearanceSettings />;
      case "ai":
        return <AISettings />;
      case "plugins":
        return <PluginsSettings />;
      case "credentials":
        return <CredentialsSettings />;
      case "automation":
        return <AutomationSettings />;
      case "about-data":
        return <AboutDataSettings />;
      case "feeds-folders":
        return (
          <FeedsFoldersSettings
            segment={feedsFoldersSegment}
            onSegmentChange={setFeedsFoldersSegment}
          />
        );
      case "advanced":
        return <AdvancedSettings />;
      case "recommend-tags":
        return <RecommendSettings />;
      default:
        return null;
    }
  };

  const getTitle = () => {
    switch (activeTab) {
      case "general":
        return t("settings.general");
      case "network":
        return t("settings.network");
      case "appearance":
        return t("settings.appearance");
      case "ai":
        return t("settings.ai");
      case "plugins":
        return t("plugins.title");
      case "credentials":
        return t("settings.credentials");
      case "automation":
        return t("automation.title");
      case "about-data":
        return t("settings.about_data");
      case "feeds-folders":
        return t("settings.subscriptions_and_folders");
      case "advanced":
        return t("settings.advanced");
      case "recommend-tags":
        return t("settings.recommend_tags");
      default:
        return t("settings.title");
    }
  };

  // 移动端下拉与桌面侧栏共用同一分组（SETTINGS_TAB_GROUPS），顺序一致。
  const tabSections = SETTINGS_TAB_GROUPS.map((group) => ({
    id: group.id,
    label: t(group.labelKey),
    options: group.tabs.map((id) => ({
      value: id,
      label: t(SETTINGS_TAB_LABEL_KEYS[id]),
    })),
  }));

  // 外观 / 订阅与文件夹 / AI 自带「固定子标签条 + 独立滚动正文」两段结构：
  // 不再塞进全局滚动容器，否则子标签条只能 sticky 贴在滚动区里、滚动时会盖住首屏内容。
  const usesSplitContentLayout =
    activeTab === "appearance" ||
    activeTab === "feeds-folders" ||
    activeTab === "ai";

  // Mobile layout
  if (isMobile) {
    return (
      <Dialog
      open={open}
      // C-①：子浮层（规则编辑器 HeroUI Drawer，portal 到 body）开着时切非 modal ——
      // Radix modal 的滚动锁只认自己 content，Drawer 在外面会被吃掉 wheel/touchmove；
      // 非 modal 时 Radix 不挂滚动锁，Drawer.Body 自由滚。Esc/外部点击仍由下面两道 guard 拦住，
      // 遮罩由 Drawer 自己的 Backdrop 补（桌面 620px 抽屉/移动全屏都有全屏 backdrop）。
      modal={!childOverlayOpen}
      onOpenChange={(next) => (next ? onOpenChange(true) : tryLeave(() => onOpenChange(false)))}
    >
        <DialogContent
          className="!inset-0 !translate-x-0 !translate-y-0 h-dvh w-full max-w-none max-h-none rounded-none bg-background p-0 overflow-hidden gap-0"
          onInteractOutside={guardOutsideDismiss}
          onFocusOutside={preventFocusOutside}
          onEscapeKeyDown={guardEscape}
        >
          <div className="flex h-full min-h-0 flex-col bg-background safe-area-inset">
            {/* Header */}
            <div className="flex items-center justify-between gap-3 px-4 py-3 border-b border-border shrink-0">
              <HostSelect
                ariaLabel={t("settings.title")}
                value={activeTab}
                onChange={(value) => tryLeave(() => setActiveTab(value as SettingsTab))}
                sections={tabSections}
                className="flex-1"
              />
              <button
                onClick={() => tryLeave(() => onOpenChange(false))}
                className={cn(
                  "flex size-11 shrink-0 items-center justify-center rounded-[var(--radius)] md:size-auto md:p-1.5",
                  "text-muted-foreground hover:text-foreground hover:bg-secondary",
                  "transition-colors focus:outline-none",
                )}
                aria-label={t("entry.close")}
              >
                <svg
                  className="size-5"
                  fill="none"
                  stroke="currentColor"
                  viewBox="0 0 24 24"
                >
                  <path
                    strokeLinecap="round"
                    strokeLinejoin="round"
                    strokeWidth={2}
                    d="M6 18L18 6M6 6l12 12"
                  />
                </svg>
              </button>
            </div>

            {/* Content */}
            <div
              data-testid="settings-content"
              data-layout={usesSplitContentLayout ? "split" : "scroll"}
              className={cn(
                "min-h-0 flex-1",
                usesSplitContentLayout
                  ? "flex flex-col overflow-hidden"
                  : "overflow-auto px-4 py-4",
              )}
            >
              {renderContent()}
            </div>
            {unsavedDialog}
          </div>
        </DialogContent>
      </Dialog>
    );
  }

  // Desktop layout
  return (
    <Dialog
      open={open}
      /*
       * 1124：桌面版恒为**非模态**。
       * - Radix 的 `DialogOverlay` 源码是 `context.modal ? <Overlay/> : null` —— 非模态连遮罩都不渲染，
       *   用户要的「背景不再被模糊、直接看到效果」由此达成（不需要另造一个透明遮罩变体）。
       * - 模态那套还会 `disableOutsidePointerEvents`（给 body 打 `pointer-events:none`）+
       *   `hideOthers`（给其余节点打 aria-hidden）+ 焦点陷阱，背后既点不动也读屏读不到；
       *   非模态三者都没有，背后列表照常可点可滚。
       * - 顺带把 C-① 那个「子浮层开着时切非 modal」的分支收掉了：本来就恒非模态，
       *   规则编辑器 Drawer 的滚动锁不会再被 Radix 抢走。
       */
      modal={false}
      onOpenChange={(next) => (next ? onOpenChange(true) : tryLeave(() => onOpenChange(false)))}
    >
      <DialogContent
        ref={drag.dialogRef}
        // 拖动位移叠在 Radix 的居中位移上（`-translate-x-1/2 -translate-y-1/2`）
        style={{ transform: drag.transform }}
        className={cn(
          "w-[950px] h-[800px] max-w-[95vw] max-h-[90vh] p-0 overflow-hidden gap-0",
          /*
           * 遮罩没了之后窗口和背后的内容直接贴在一起，得自己撑出层次：
           * - 底色换成组件库的浮层 token `--overlay`（`bg-overlay`，亮暗各一档），
           *   比页面底色 `--background` 亮一档 —— 用 `bg-background` 的话窗口和背后同色，
           *   边框以内根本看不出这是一扇窗。
           * - `shadow-2xl` 是 Nextflux 设置窗的原值（`Settings.jsx` 的 DesktopSettings：
           *   `w-[700px] ... border shadow-2xl`），本项目 SearchModal / 视频预览这些
           *   「浮在内容上的窗」也都是它，所以照抄，不另编阴影。
           */
          "bg-overlay shadow-2xl",
        )}
        onInteractOutside={blockOutsideDismiss}
        onFocusOutside={preventFocusOutside}
        onEscapeKeyDown={guardEscape}
      >
        <div className="flex h-full">
          <SettingsSidebar
            activeTab={activeTab}
            onTabChange={(tab) => tryLeave(() => setActiveTab(tab))}
          />

          <div className="relative flex h-full min-w-0 flex-1 flex-col bg-overlay">
            {/* Header —— 23-3：整条标题栏就是拖动把手（`touch-none` 挡住触控板滚动/选择，
                交互元素在 hook 里被排除，所以点得到里面的任何控件） */}
            <div
              {...drag.handleProps}
              ref={drag.handleRef}
              className="flex cursor-move touch-none select-none items-center gap-2 border-b border-border px-6 py-4"
            >
              <GripVertical className="size-4 shrink-0 text-muted-foreground/60" />
              <DialogTitle className="text-xl font-bold">
                {getTitle()}
              </DialogTitle>
            </div>

            {/* Content */}
            <div
              data-testid="settings-content"
              data-layout={usesSplitContentLayout ? "split" : "scroll"}
              className={cn(
                "min-h-0 flex-1",
                usesSplitContentLayout
                  ? "flex flex-col overflow-hidden"
                  : "overflow-auto px-6 py-4",
              )}
            >
              {renderContent()}
            </div>
            {unsavedDialog}

            {/* Close button */}
            <button
              onClick={() => tryLeave(() => onOpenChange(false))}
              className={cn(
                "absolute right-4 top-4 rounded-[var(--radius)] p-1.5",
                "text-muted-foreground hover:text-foreground hover:bg-secondary",
                "transition-colors focus:outline-none focus-visible:ring-2 focus-visible:ring-ring",
              )}
              aria-label={t("entry.close")}
            >
              <svg
                className="size-4"
                fill="none"
                stroke="currentColor"
                viewBox="0 0 24 24"
              >
                <path
                  strokeLinecap="round"
                  strokeLinejoin="round"
                  strokeWidth={2}
                  d="M6 18L18 6M6 6l12 12"
                />
              </svg>
            </button>
          </div>
        </div>
      </DialogContent>
    </Dialog>
  );
}
