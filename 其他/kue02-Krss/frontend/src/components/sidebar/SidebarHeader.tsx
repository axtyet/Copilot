import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";
import {
  AddIcon,
  BoltIcon,
  FolderIcon,
  FolderPlusIcon,
  RssIcon,
  UploadIcon,
} from "@/components/ui/icons";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import { useFilterEditorStore } from "@/stores/filter-editor-store";
import { useOpmlImportStore } from "@/stores/opml-import-store";

// NextFlux 的 Button size="sm" variant="ghost" isIconOnly：实测 32×32 全圆，图标 16px，按压 0.97
const actionButtonStyles = cn(
  "dropdown-trigger inline-flex items-center justify-center",
  "rounded-full size-8",
  "transition-colors duration-150",
  "hover:bg-item-hover data-[state=open]:bg-item-hover",
  "disabled:cursor-not-allowed disabled:opacity-50",
);

/** 菜单行度量统一由 DropdownMenuItem（HeroUI .menu-item）提供，这里只压前景色 */
const menuItemStyles = cn("text-foreground/90");

interface SidebarHeaderProps {
  title?: string;
  onAddClick?: () => void;
  /** 「新增分类」——不传就不显示这一项 */
  onCreateFolder?: () => void;
  /**
   * 移动端抽屉头部 —— 只在移动端（Sidebar 传 isMobile 时）为 true。
   * 仅用于加一条细发丝线与更舒展的留白；不渲染任何关闭键（用户要求去掉右上角 X）。
   */
  mobile?: boolean;
}

function KrssLogo({ className }: { className?: string }) {
  return (
    <img src="/logo.svg" alt="Krss" className={cn(className, "rounded")} />
  );
}

export function SidebarHeader({
  title = "Krss",
  onAddClick,
  onCreateFolder,
  mobile,
}: SidebarHeaderProps) {
  const { t } = useTranslation();
  // 「新建自动化」= 直接开规则编辑器抽屉（空规则），不用先跑去设置页
  const openNewAutomation = () => useFilterEditorStore.getState().openNew();
  // 「新建智能文件夹」= 同一个编辑器切到视图模式（kind = view）
  const openNewSmartFolder = () => useFilterEditorStore.getState().openNewView();
  // 「导入订阅源」= 打开 App 顶层的 OPML 导入弹窗
  const openImportFeeds = () => useOpmlImportStore.getState().openDialog();

  return (
    <div
      className={cn(
        "flex items-center justify-between gap-2 p-2",
        // 移动端：更舒展的留白，并与下方内容用一条细发丝线分隔
        mobile && "border-b border-border/60 px-3 py-2.5",
      )}
    >
      {/* Logo and title（对齐 Nextflux 的 sidebar-header：p-2 / gap-2 / 32px logo / 14px 名称） */}
      <div className="flex items-center gap-2 text-sm font-semibold leading-tight">
        <KrssLogo className="size-8 rounded-lg" />
        <span className="tracking-tight">{title}</span>
      </div>

      {/* Action buttons */}
      <div className="relative flex items-center gap-1">
        {/* 加号：下拉里放「添加订阅源 / 新建自动化 / 新建智能文件夹 / 新增分类 / 导入订阅源」 */}
        <DropdownMenu>
          <DropdownMenuTrigger asChild>
            <button
              type="button"
              className={actionButtonStyles}
              aria-label={t("actions.add_feed")}
            >
              <AddIcon className="size-4 text-muted-foreground" />
            </button>
          </DropdownMenuTrigger>
          <DropdownMenuContent align="end" sideOffset={4} className="z-[60]">
            <DropdownMenuItem className={menuItemStyles} onSelect={onAddClick}>
              <RssIcon className="size-4 shrink-0 text-muted-foreground" />
              <span>{t("actions.add_feed")}</span>
            </DropdownMenuItem>
            <DropdownMenuItem
              className={menuItemStyles}
              onSelect={openNewAutomation}
            >
              <BoltIcon className="size-4 shrink-0 text-muted-foreground" />
              <span>{t("sidebar.new_automation")}</span>
            </DropdownMenuItem>
            <DropdownMenuItem
              className={menuItemStyles}
              onSelect={openNewSmartFolder}
            >
              <FolderPlusIcon className="size-4 shrink-0 text-muted-foreground" />
              <span>{t("sidebar.new_smart_folder")}</span>
            </DropdownMenuItem>
            {onCreateFolder && (
              <DropdownMenuItem
                className={menuItemStyles}
                onSelect={onCreateFolder}
              >
                <FolderIcon className="size-4 shrink-0 text-muted-foreground" />
                <span>{t("folder.create")}</span>
              </DropdownMenuItem>
            )}
            <DropdownMenuItem
              className={menuItemStyles}
              onSelect={openImportFeeds}
            >
              <UploadIcon className="size-4 shrink-0 text-muted-foreground" />
              <span>{t("sidebar.import_feeds")}</span>
            </DropdownMenuItem>
          </DropdownMenuContent>
        </DropdownMenu>
      </div>
    </div>
  );
}
