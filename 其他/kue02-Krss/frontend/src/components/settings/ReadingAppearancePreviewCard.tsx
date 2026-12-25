import { useState } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";

import { ReadingAppearanceEditor } from "@/components/settings/ReadingAppearanceEditor";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";

/**
 * 设置 → 外观 →「正文外观」的入口。
 *
 * 只有一枚「编辑外观」按钮；真正的编辑器在居中弹窗里（`ReadingAppearanceEditor`
 * 的样例画布），与正文就地编辑共用同一套角色与控件，避免重复的预览/UI。
 */
export function ReadingAppearancePreviewCard() {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);

  return (
    <>
      <Button size="sm" variant="tertiary" onPress={() => setOpen(true)}>
        {t("appearance_reading.role_editor_open")}
      </Button>

      <Dialog open={open} onOpenChange={setOpen}>
        <DialogContent className="max-w-4xl p-0">
          <DialogHeader className="border-b border-border px-5 py-4">
            <DialogTitle>{t("appearance_reading.role_editor_title")}</DialogTitle>
            <DialogDescription>
              {t("appearance_reading.role_editor_desc")}
            </DialogDescription>
          </DialogHeader>
          <div className="max-h-[75vh] overflow-auto p-5">
            <ReadingAppearanceEditor showSample />
          </div>
        </DialogContent>
      </Dialog>
    </>
  );
}
