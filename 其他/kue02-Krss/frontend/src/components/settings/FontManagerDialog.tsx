import { useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { AlertDialog, Button, EmptyState, ProgressBar } from "@heroui/react";
import { Loader2, Trash2, Type, UploadCloud } from "lucide-react";

import { deleteFont, uploadFont } from "@/api";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { reloadLocalFonts, useLocalFonts } from "@/hooks/useLocalFonts";
import { localFontValue, resolveReadingFontStack } from "@/lib/reading-fonts";
import { cn } from "@/lib/utils";
import { showToast } from "@/stores/toast-store";

const MAX_FONT_BYTES = 30 * 1024 * 1024;
const ACCEPT = ".woff2,.woff,.ttf,.otf";
const ALLOWED_EXT = /\.(woff2|woff|ttf|otf)$/i;

interface FontManagerDialogProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

function formatSize(bytes: number): string {
  if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  return `${Math.max(1, Math.round(bytes / 1024))} KB`;
}

/** 后端按魔数给出 truetype/opentype/woff/woff2，展示成短格式名更清爽。 */
function formatLabel(format: string): string {
  switch (format.toLowerCase()) {
    case "truetype":
      return "TTF";
    case "opentype":
      return "OTF";
    case "woff":
      return "WOFF";
    case "woff2":
      return "WOFF2";
    default:
      return format.toUpperCase();
  }
}

/**
 * 自托管字体管理（issue #6）：上传 / 查看 / 删除 data/fonts 下的字体。
 * 上传与「直接把文件放进挂载目录」两条入口共用同一目录，这里只是前者的图形入口。
 */
export function FontManagerDialog({ open, onOpenChange }: FontManagerDialogProps) {
  const { t } = useTranslation();
  const fonts = useLocalFonts();
  const inputRef = useRef<HTMLInputElement>(null);
  const [uploading, setUploading] = useState(false);
  const [uploadingName, setUploadingName] = useState("");
  const [dragging, setDragging] = useState(false);
  const [pendingDelete, setPendingDelete] = useState<string | null>(null);
  const [deleting, setDeleting] = useState(false);

  const handleFiles = async (fileList: FileList | null) => {
    const file = fileList?.[0];
    if (!file) return;
    if (!ALLOWED_EXT.test(file.name)) {
      showToast(t("appearance_reading.font_invalid"));
      return;
    }
    if (file.size > MAX_FONT_BYTES) {
      showToast(t("appearance_reading.font_too_large"));
      return;
    }
    setUploadingName(file.name);
    setUploading(true);
    try {
      const saved = await uploadFont(file);
      await reloadLocalFonts();
      showToast(t("appearance_reading.font_upload_ok", { name: saved.name }));
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      showToast(message || t("appearance_reading.font_upload_failed"));
    } finally {
      setUploading(false);
      setUploadingName("");
      if (inputRef.current) inputRef.current.value = "";
    }
  };

  const confirmDelete = async () => {
    if (!pendingDelete) return;
    setDeleting(true);
    try {
      await deleteFont(pendingDelete);
      await reloadLocalFonts();
      showToast(t("appearance_reading.font_delete_ok"));
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      showToast(message || t("appearance_reading.font_delete_failed"));
    } finally {
      setDeleting(false);
      setPendingDelete(null);
    }
  };

  return (
    <>
      <Dialog open={open} onOpenChange={onOpenChange}>
        <DialogContent className="flex max-h-[85vh] w-[calc(100%-2rem)] max-w-2xl flex-col gap-0 overflow-hidden p-0">
          <DialogHeader className="flex-none border-b border-border/60 px-5 pb-4 pt-5">
            <DialogTitle className="text-base font-semibold leading-6">
              {t("appearance_reading.font_manage_title")}
            </DialogTitle>
            <DialogDescription className="text-sm leading-relaxed">
              {t("appearance_reading.font_manage_desc")}
            </DialogDescription>
          </DialogHeader>

          <input
            ref={inputRef}
            type="file"
            accept={ACCEPT}
            className="hidden"
            onChange={(event) => void handleFiles(event.target.files)}
          />

          <div className="flex min-h-0 flex-1 flex-col gap-4 overflow-y-auto px-5 py-4">
            <button
              type="button"
              disabled={uploading}
              onClick={() => inputRef.current?.click()}
              onDragOver={(event) => {
                event.preventDefault();
                if (!uploading) setDragging(true);
              }}
              onDragLeave={(event) => {
                if (!event.currentTarget.contains(event.relatedTarget as Node | null)) {
                  setDragging(false);
                }
              }}
              onDrop={(event) => {
                event.preventDefault();
                setDragging(false);
                if (!uploading) void handleFiles(event.dataTransfer.files);
              }}
              className={cn(
                "group flex w-full flex-col gap-2.5 rounded-xl border border-dashed px-4 py-3.5 text-left transition-colors",
                "outline-none focus-visible:ring-2 focus-visible:ring-focus focus-visible:ring-offset-2 focus-visible:ring-offset-background",
                dragging
                  ? "border-primary bg-primary/5"
                  : "border-border hover:border-primary/50 hover:bg-content2/40",
                uploading && "cursor-wait",
              )}
            >
              <span className="flex w-full items-center gap-3.5">
                <span
                  className={cn(
                    "flex size-10 shrink-0 items-center justify-center rounded-lg bg-content2 transition-colors",
                    uploading
                      ? "text-primary"
                      : "text-muted-foreground group-hover:text-primary",
                  )}
                >
                  {uploading ? (
                    <Loader2 className="size-5 animate-spin" />
                  ) : (
                    <UploadCloud className="size-5" />
                  )}
                </span>
                <span className="min-w-0 flex-1">
                  <span className="block truncate text-sm font-medium text-foreground">
                    {uploading
                      ? t("appearance_reading.font_uploading_name", {
                          name: uploadingName,
                        })
                      : dragging
                        ? t("appearance_reading.font_drop_active")
                        : t("appearance_reading.font_drop_hint")}
                  </span>
                  <span className="mt-0.5 block truncate text-xs text-muted-foreground">
                    {uploading
                      ? t("appearance_reading.font_uploading_hint")
                      : t("appearance_reading.font_drop_sub")}
                  </span>
                </span>
              </span>
              {uploading && (
                <ProgressBar
                  isIndeterminate
                  aria-label={t("appearance_reading.font_uploading")}
                  className="block w-full"
                >
                  <ProgressBar.Track className="h-1 bg-content2">
                    <ProgressBar.Fill />
                  </ProgressBar.Track>
                </ProgressBar>
              )}
            </button>

            {fonts.length === 0 ? (
              <EmptyState className="flex flex-col items-center justify-center gap-2 px-6 py-10 text-center">
                <span className="flex size-11 items-center justify-center rounded-full bg-content2 text-muted-foreground">
                  <Type className="size-5" />
                </span>
                <p className="text-sm font-medium text-foreground">
                  {t("appearance_reading.font_empty")}
                </p>
                <p className="max-w-[46ch] text-xs leading-relaxed text-muted-foreground">
                  {t("appearance_reading.font_empty_hint")}
                </p>
              </EmptyState>
            ) : (
              <ul className="divide-y divide-border/50 overflow-hidden rounded-xl border border-border/60">
                {fonts.map((font) => {
                  const stack =
                    resolveReadingFontStack(localFontValue(font.id)) ?? undefined;
                  return (
                    <li
                      key={font.id}
                      className="group flex items-center gap-3 px-4 py-2.5 transition-colors hover:bg-content2/50"
                    >
                      <div className="min-w-0 flex-1">
                        <div
                          className="truncate text-[15px] leading-6 text-foreground"
                          style={{ fontFamily: stack }}
                          title={font.name}
                        >
                          {font.name}
                        </div>
                        <div className="mt-0.5 flex items-center gap-1.5 text-xs text-muted-foreground">
                          <span>{formatLabel(font.format)}</span>
                          <span aria-hidden>·</span>
                          <span className="tabular-nums">{formatSize(font.size)}</span>
                        </div>
                      </div>
                      <Button
                        size="sm"
                        variant="ghost"
                        isIconOnly
                        className="text-muted-foreground/70 transition-colors hover:bg-danger/10 hover:text-danger"
                        aria-label={t("appearance_reading.font_delete")}
                        onPress={() => setPendingDelete(font.id)}
                      >
                        <Trash2 className="size-4" />
                      </Button>
                    </li>
                  );
                })}
              </ul>
            )}
          </div>

          <div className="flex flex-none items-center justify-between gap-3 border-t border-border/60 px-5 py-3">
            <span className="text-xs text-muted-foreground">
              {t("appearance_reading.font_count", { count: fonts.length })}
            </span>
            <Button size="sm" variant="tertiary" onPress={() => onOpenChange(false)}>
              {t("appearance_reading.font_close")}
            </Button>
          </div>
        </DialogContent>
      </Dialog>

      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={pendingDelete !== null}
          onOpenChange={(next) => !next && setPendingDelete(null)}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-md">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("appearance_reading.font_delete_confirm_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="text-sm text-muted-foreground">
                  {t("appearance_reading.font_delete_confirm_body")}
                </div>
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button size="sm" variant="ghost" onPress={() => setPendingDelete(null)}>
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="danger"
                  isDisabled={deleting}
                  onPress={() => void confirmDelete()}
                >
                  {t("appearance_reading.font_delete")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>
    </>
  );
}
