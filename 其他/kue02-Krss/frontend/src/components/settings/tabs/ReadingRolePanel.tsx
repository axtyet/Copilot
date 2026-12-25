import { Button } from "@heroui/react";
import { useTranslation } from "react-i18next";

import { RoleStyleControls } from "@/components/settings/tabs/RoleStyleControls";
import type { ReadingRole, RoleDefaultValue, RoleStyle, RoleStyleKey } from "@/lib/reading-style";

/**
 * 「单个角色的属性编辑面板」——设置页右栏与正文就地编辑的悬浮检查器共用。
 *
 * 只渲染控件 + 底部的说明/恢复默认；外层的标题栏（角色名、关闭按钮、浮层定位）
 * 由各自的容器负责。这样两处只维护一套控件与重置逻辑。
 */
export function ReadingRolePanel({
  role,
  value,
  onSetProp,
  onSetProps,
  onReset,
  canReset,
  defaultOverrides,
}: {
  role: ReadingRole;
  value: RoleStyle;
  onSetProp: (prop: RoleStyleKey, value: unknown) => void;
  onSetProps: (updates: Partial<Record<RoleStyleKey, unknown>>) => void;
  onReset: () => void;
  canReset: boolean;
  /** 随全局字号变化的动态默认值。 */
  defaultOverrides?: Partial<Record<RoleStyleKey, RoleDefaultValue>>;
}) {
  const { t } = useTranslation();
  return (
    <div className="space-y-2">
      <RoleStyleControls
        role={role}
        value={value}
        onSetProp={onSetProp}
        onSetProps={onSetProps}
        defaultOverrides={defaultOverrides}
      />
      <div className="flex items-center justify-between gap-2 px-1">
        <p className="text-xs text-muted-foreground">
          {t("appearance_reading.role_default_hint")}
        </p>
        {/* 只有该角色有修改过的值时才出现「恢复默认」；未修改不渲染禁用占位。 */}
        {canReset ? (
          <Button size="sm" variant="tertiary" onPress={onReset}>
            {t("appearance_reading.role_reset")}
          </Button>
        ) : null}
      </div>
    </div>
  );
}
