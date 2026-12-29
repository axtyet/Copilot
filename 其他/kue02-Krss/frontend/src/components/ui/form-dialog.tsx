import * as React from "react";
import { DialogContent, DialogHeader } from "@/components/ui/dialog";
import { cn } from "@/lib/utils";

/**
 * 通用长表单弹层承载结构：限制在视口内（max-height: calc(100dvh - 2rem)）为 flex 纵向布局，
 * 标题与底部操作区固定，中间表单主体 min-h-0 overflow-y-auto 滚动。
 *
 * 不针对任何具体弹层/插件做特判；任意 manifest 字段、规则、设置项或长表单都可复用它，
 * 避免内容超出视口后无法滚到底。
 */
export function FormDialogContent({
  className,
  ...props
}: React.ComponentProps<typeof DialogContent>) {
  return (
    <DialogContent
      data-slot="form-dialog-content"
      className={cn(
        "flex max-h-[calc(100dvh-2rem)] max-w-lg flex-col overflow-hidden p-0",
        className,
      )}
      {...props}
    />
  );
}

export function FormDialogHeader({
  className,
  ...props
}: React.HTMLAttributes<HTMLDivElement>) {
  return (
    <DialogHeader
      data-slot="form-dialog-header"
      className={cn("shrink-0 border-b border-border p-4", className)}
      {...props}
    />
  );
}

export function FormDialogBody({
  className,
  ...props
}: React.HTMLAttributes<HTMLDivElement>) {
  return (
    <div
      data-slot="form-dialog-body"
      className={cn(
        "min-h-0 flex-1 space-y-4 overflow-y-auto overscroll-contain px-4 pb-4",
        className,
      )}
      {...props}
    />
  );
}

export function FormDialogFooter({
  className,
  ...props
}: React.HTMLAttributes<HTMLDivElement>) {
  return (
    <div
      data-slot="form-dialog-footer"
      className={cn(
        "flex shrink-0 flex-wrap items-center justify-end gap-2 border-t border-border bg-background px-4 py-4",
        className,
      )}
      {...props}
    />
  );
}
