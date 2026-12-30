import { useState } from "react";
import { useTranslation } from "react-i18next";
import { Button, Popover } from "@heroui/react";
import { Check } from "lucide-react";
import { ChevronIcon } from "@/components/ui/icons";
import type { SelectOption } from "@/components/ui/select";
import { buildFeedFolderTree, type FeedFolderTreeNode } from "@/lib/feed-folder-options";
import { cn } from "@/lib/utils";

interface FeedFolderTreeSelectProps {
  ariaLabel: string;
  value: string;
  onChange: (value: string) => void;
  /** 与普通文件夹 Select 同一份选项（首项空 value 为「无文件夹」，其余带 depth） */
  options: SelectOption[];
  disabled?: boolean;
  className?: string;
}

/**
 * 编辑订阅里的文件夹选择器：与侧边栏第一栏一致的树形交互。
 * - 有子文件夹的节点左侧显示下拉三角，点击只展开/收起；
 * - 子级缩进并带一条垂直引导线（border-l），与侧边栏 FeedCategory 的层级样式一致；
 * - 点文件夹名本身才选中并关闭弹层；「无文件夹」置顶。
 */
export function FeedFolderTreeSelect({
  ariaLabel,
  value,
  onChange,
  options,
  disabled = false,
  className,
}: FeedFolderTreeSelectProps) {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const [collapsedIds, setCollapsedIds] = useState<Set<string>>(() => new Set());
  const noFolder = options.find((option) => option.value === "");
  const tree = buildFeedFolderTree(options);
  const selectedLabel =
    options.find((option) => option.value === value)?.label ?? "";

  const toggleFolder = (folderId: string) => {
    setCollapsedIds((prev) => {
      const next = new Set(prev);
      if (next.has(folderId)) next.delete(folderId);
      else next.add(folderId);
      return next;
    });
  };

  const handleSelect = (nextValue: string) => {
    onChange(nextValue);
    setOpen(false);
  };

  const renderNode = (node: FeedFolderTreeNode, depth: number) => {
    const hasChildren = node.children.length > 0;
    const collapsed = collapsedIds.has(node.value);
    const selected = value === node.value;
    const toggleLabel = `${t(collapsed ? "common.expand" : "common.collapse")} ${node.label}`;
    return (
      <div
        key={node.value}
        data-folder-tree-depth={depth}
        className={depth > 0 ? "ml-4 border-l border-border/50 pl-1" : undefined}
      >
        <div
          className={cn(
            "flex items-center gap-0.5 rounded-[8px] pr-1.5 transition-colors",
            selected ? "bg-secondary" : "hover:bg-secondary/60",
          )}
        >
          {hasChildren ? (
            <button
              type="button"
              aria-label={toggleLabel}
              aria-expanded={!collapsed}
              title={toggleLabel}
              onClick={() => toggleFolder(node.value)}
              className="flex size-7 shrink-0 items-center justify-center rounded-[6px] text-muted-foreground transition-colors hover:bg-secondary/80 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
            >
              <ChevronIcon
                className={cn(
                  "size-4 transition-transform duration-200",
                  !collapsed && "rotate-90",
                )}
              />
            </button>
          ) : (
            <span aria-hidden="true" className="size-7 shrink-0" />
          )}
          <button
            type="button"
            role="option"
            aria-selected={selected}
            onClick={() => handleSelect(node.value)}
            className="flex min-w-0 flex-1 items-center gap-2 py-1.5 text-left text-[0.8125rem] font-medium text-foreground outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring rounded-[6px]"
          >
            <span className="min-w-0 truncate">{node.label}</span>
            {selected && (
              <Check className="ml-auto size-3.5 shrink-0 text-primary" aria-hidden="true" />
            )}
          </button>
        </div>
        {hasChildren && !collapsed && (
          <div>
            {node.children.map((child) => renderNode(child, depth + 1))}
          </div>
        )}
      </div>
    );
  };

  return (
    <Popover.Root
      isOpen={open && !disabled}
      onOpenChange={(next) => {
        if (!disabled) setOpen(next);
      }}
    >
      <Popover.Trigger>
        <Button
          variant="ghost"
          aria-label={ariaLabel}
          isDisabled={disabled}
          className={cn(
            "h-10 w-full justify-between gap-2 rounded-[10px] border border-border bg-card px-3 text-sm font-normal text-foreground shadow-none transition-colors",
            "data-[hovered=true]:bg-secondary/40 data-[pressed=true]:bg-secondary/60",
            disabled && "cursor-not-allowed opacity-50",
            className,
          )}
        >
          <span className="min-w-0 truncate">{selectedLabel}</span>
          <ChevronIcon className="size-4 shrink-0 rotate-90 text-muted-foreground" />
        </Button>
      </Popover.Trigger>
      <Popover.Content
        placement="bottom start"
        className="w-72 max-w-[calc(100vw-2rem)] max-h-80 overflow-y-auto p-1.5"
      >
        <div role="listbox" aria-label={ariaLabel} className="flex flex-col gap-0.5">
          {noFolder && (
            <div
              className={cn(
                "flex items-center gap-0.5 rounded-[8px] pr-1.5 transition-colors",
                value === ""
                  ? "bg-secondary"
                  : "hover:bg-secondary/60",
              )}
            >
              <span aria-hidden="true" className="size-7 shrink-0" />
              <button
                type="button"
                role="option"
                aria-selected={value === ""}
                onClick={() => handleSelect("")}
                className="flex min-w-0 flex-1 items-center gap-2 py-1.5 text-left text-[0.8125rem] font-medium text-foreground outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring rounded-[6px]"
              >
                <span className="min-w-0 truncate">{noFolder.label}</span>
                {value === "" && (
                  <Check className="ml-auto size-3.5 shrink-0 text-primary" aria-hidden="true" />
                )}
              </button>
            </div>
          )}
          {tree.map((node) => renderNode(node, 0))}
        </div>
      </Popover.Content>
    </Popover.Root>
  );
}
