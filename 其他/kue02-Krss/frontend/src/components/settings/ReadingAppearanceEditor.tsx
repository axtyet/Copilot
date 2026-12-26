import { useState } from "react";
import { useTranslation } from "react-i18next";
import { AlertDialog, Button } from "@heroui/react";
import { RotateCcw } from "lucide-react";

import { ReadingStylePreview } from "@/components/settings/tabs/ReadingStylePreview";
import { ReadingRolePanel } from "@/components/settings/tabs/ReadingRolePanel";
import { Select, type SelectSection } from "@/components/ui/select";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "@/components/ui/tooltip";
import { useReadingStyleEditor } from "@/hooks/useReadingStyleEditor";
import { useUISettingKey } from "@/hooks/useUISettings";
import { isReadingRole, resolveRoleDefaults, type ReadingRole } from "@/lib/reading-style";
import { cn } from "@/lib/utils";

/**
 * 「正文外观编辑器」——设置页与正文就地编辑**唯一**的角色编辑界面。
 *
 * 两个入口只换外壳与画布，编辑器本体是同一份：
 *  - 设置页：居中弹窗 + 样例画布（`showSample`，可点样例里的部位选角色）；
 *  - 正文页：右侧抽屉 + 真实文章画布（文章本身在抽屉后面）。
 *
 * 角色选择用一棵分组下拉（标题 / 正文 / 内容块 / 行内），而不是一排平铺的角色按钮：
 * 13 个角色按钮在 320–360px 的栏宽里会挤成 5～6 行、把控件区压到只剩两三行；
 * 下拉固定占一行，控件区拿回两百多像素。正文页里某角色在本文没有实例时，下拉仍可改
 * （改动对该角色全局生效），只是画布上选不中——这比「本文没有就藏起来」更可预期。
 */
export function ReadingAppearanceEditor({
  showSample = false,
  initialRole = "body",
  className,
}: {
  /** 是否在编辑器内渲染可点击的样例画布（设置页用 true，正文抽屉用 false）。 */
  showSample?: boolean;
  /** 初始选中的角色（正文就地编辑时由被点元素传入）。 */
  initialRole?: ReadingRole;
  className?: string;
}) {
  const { t } = useTranslation();
  const [role, setRole] = useState<ReadingRole>(initialRole);
  const [confirmResetAll, setConfirmResetAll] = useState(false);
  // 正文里点了别的元素时，外部传入的 initialRole 变了要在渲染期同步（不用 effect，避免级联渲染）。
  const [seenInitial, setSeenInitial] = useState<ReadingRole>(initialRole);
  if (initialRole !== seenInitial) {
    setSeenInitial(initialRole);
    setRole(initialRole);
  }

  const { readingStyle, effectiveStyle, setProp, setProps, resetRole, hasRoleOverride, hasAnyOverride, resetAll } =
    useReadingStyleEditor();

  const showLineNumbers = useUISettingKey("showLineNumbers") as boolean;
  const entryFontFamily = useUISettingKey("entryFontFamily") as string;
  const entryFontSize = useUISettingKey("entryFontSize") as number;
  const entryLineHeight = useUISettingKey("entryLineHeight") as number;
  const entryFontWeight = useUISettingKey("entryFontWeight") as number;
  const entryFontColor = useUISettingKey("entryFontColor") as string;
  const entryBoldFontColor = useUISettingKey("entryBoldFontColor") as string;
  const legacy = {
    entryFontFamily,
    entryFontSize,
    entryLineHeight,
    entryFontWeight,
    entryFontColor,
    entryBoldFontColor,
  };

  // 小标题/引用/表格/正文段间距等默认值随全局字号变化，控件上要显示当前真实值。
  const roleDefaults = resolveRoleDefaults(role, {
    fontSize: typeof entryFontSize === "number" && entryFontSize > 0 ? entryFontSize : 16,
    lineHeight:
      typeof entryLineHeight === "number" && entryLineHeight > 0 ? entryLineHeight : 1.8,
  });

  // 分组 id 用固定 slug，不拿翻译文案当集合标识：换语言时 id 不变，也不会因为两种语言把两组
  // 翻成同一个词而撞车。
  const roleSections: SelectSection[] = [
    {
      id: "headings",
      label: t("appearance_reading.role_group_headings"),
      options: ["title", "h2", "h3", "h4", "headingSmall"].map((r) => ({
        value: r,
        label: t(`appearance_reading.role_${r}`),
      })),
    },
    {
      id: "paragraphs",
      label: t("appearance_reading.role_group_paragraphs"),
      options: ["body", "meta"].map((r) => ({
        value: r,
        label: t(`appearance_reading.role_${r}`),
      })),
    },
    {
      id: "blocks",
      label: t("appearance_reading.role_group_blocks"),
      options: ["quote", "code", "table", "image"].map((r) => ({
        value: r,
        label: t(`appearance_reading.role_${r}`),
      })),
    },
    {
      id: "inline",
      label: t("appearance_reading.role_group_inline"),
      options: ["link", "strong"].map((r) => ({
        value: r,
        label: t(`appearance_reading.role_${r}`),
      })),
    },
  ];

  // 角色下拉 + 「全部恢复默认」：两个入口共用同一行，把竖向空间留给控件。
  // 只有存在修改过的值时才显示「全部恢复默认」，未修改不渲染禁用占位。
  const roleRow = (
    <div className="flex shrink-0 items-center gap-2">
      <Select
        className="min-w-0 flex-1"
        ariaLabel={t("appearance_reading.role_select_label")}
        value={role}
        onChange={(value) => {
          // 单选分支在极少数情况（清除/异常 key）会回 ""；直接断言会把 role 写成空串，
          // 面板取不到 `role_` 键就成破坏态，所以先过一遍角色守卫。
          if (isReadingRole(value)) setRole(value);
        }}
        sections={roleSections}
      />
      {/* 只有任意角色被改过才显示「全部恢复默认」；没修改时不渲染禁用占位。 */}
      {hasAnyOverride ? (
        <TooltipProvider delayDuration={300}>
          <Tooltip>
            <TooltipTrigger asChild>
              <Button
                size="sm"
                variant="ghost"
                isIconOnly
                className="shrink-0"
                aria-label={t("appearance_reading.role_reset_all")}
                onPress={() => setConfirmResetAll(true)}
              >
                <RotateCcw className="size-4" />
              </Button>
            </TooltipTrigger>
            <TooltipContent>{t("appearance_reading.role_reset_all")}</TooltipContent>
          </Tooltip>
        </TooltipProvider>
      ) : null}
    </div>
  );

  const panel = (
    <ReadingRolePanel
      role={role}
      value={effectiveStyle[role] ?? {}}
      onSetProp={(prop, value) => setProp(role, prop, value)}
      onSetProps={(updates) => setProps(role, updates)}
      onReset={() => resetRole(role)}
      canReset={hasRoleOverride(role)}
      defaultOverrides={roleDefaults}
    />
  );

  const confirmDialog = (
    <AlertDialog>
      <Button className="hidden" aria-hidden />
      <AlertDialog.Backdrop
        isOpen={confirmResetAll}
        onOpenChange={(open) => !open && setConfirmResetAll(false)}
      >
        <AlertDialog.Container>
          <AlertDialog.Dialog className="max-w-lg">
            <AlertDialog.Header>
              <AlertDialog.Heading>
                {t("appearance_reading.role_reset_all_title")}
              </AlertDialog.Heading>
            </AlertDialog.Header>
            <AlertDialog.Body>
              <div className="text-sm text-muted-foreground">
                {t("appearance_reading.role_reset_all_description")}
              </div>
            </AlertDialog.Body>
            <AlertDialog.Footer>
              <Button size="sm" variant="ghost" onPress={() => setConfirmResetAll(false)}>
                {t("actions.cancel")}
              </Button>
              <Button
                size="sm"
                onPress={() => {
                  resetAll();
                  setConfirmResetAll(false);
                }}
              >
                {t("appearance_reading.role_reset_all_confirm")}
              </Button>
            </AlertDialog.Footer>
          </AlertDialog.Dialog>
        </AlertDialog.Container>
      </AlertDialog.Backdrop>
    </AlertDialog>
  );

  if (showSample) {
    return (
      <div
        className={cn(
          "grid gap-4 lg:grid-cols-[minmax(0,1fr)_20rem] lg:items-stretch",
          className,
        )}
        style={{ height: "min(70vh, 620px)" }}
      >
        <div className="flex min-h-0 flex-col gap-2">
          <div className="min-h-0 flex-1">
            <ReadingStylePreview
              style={readingStyle}
              legacy={legacy}
              interactive
              onSelectRole={setRole}
              showLineNumbers={showLineNumbers}
            />
          </div>
          <p className="shrink-0 px-1 text-xs text-muted-foreground">
            {t("appearance_reading.role_edit_hint")}
          </p>
        </div>
        <div className="flex min-h-0 flex-col gap-2">
          {roleRow}
          <div className="min-h-0 flex-1 overflow-y-auto pr-1">{panel}</div>
        </div>
        {confirmDialog}
      </div>
    );
  }

  return (
    <div className={cn("flex min-h-0 flex-1 flex-col gap-3", className)}>
      {roleRow}
      <div className="min-h-0 flex-1 overflow-y-auto pr-1">{panel}</div>
      {confirmDialog}
    </div>
  );
}
