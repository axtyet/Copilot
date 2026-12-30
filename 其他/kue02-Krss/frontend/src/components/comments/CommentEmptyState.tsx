import { useTranslation } from "react-i18next";
import { SocialIcon } from "@/components/ui/icons";

export function CommentEmptyState() {
  const { t } = useTranslation();
  return (
    <div className="flex flex-col items-center gap-2 py-8 text-center">
      <SocialIcon className="size-8 text-muted-foreground/60" />
      <p className="text-sm font-medium text-foreground">{t("comments.empty")}</p>
      <p className="text-[13px] leading-5 text-muted-foreground">
        {t("comments.empty_hint")}
      </p>
    </div>
  );
}
