import React from "react";
import { useTranslation } from "react-i18next";
import { Button, Label, NumberField } from "@heroui/react";
import { RotateCcw } from "lucide-react";
import { SegmentedControl } from "@/components/ui/segmented-control";
import { EntryColorPicker } from "@/components/settings/tabs/EntryColorPicker";
import { FontPairSelector } from "@/components/settings/FontPairSelector";
import { useUISettingActions, useUISettingKey } from "@/hooks/useUISettings";
import { getRoleDef, ROLE_DEFAULTS, type ReadingRole, type RoleStyle } from "@/lib/reading-style";
import type { RoleDefaultValue, RoleStyleKey } from "@/lib/reading-style";

/**
 * 「某个角色 × 精选属性」的控件组，设置页「按角色精修」与正文就地编辑的悬浮检查器
 * 共用这一份，避免两处控件逻辑各写一套。
 *
 * 受控：value 为该角色的覆盖对象（未设置的属性不出现）；onSetProp 收到
 * `(prop, value)`，value 传 undefined/"" 表示清空该属性。
 */

/** 设置行：左说明 + 右控件（紧凑两行布局）。 */
export function RolePropRow({
  label,
  hint,
  children,
}: {
  label: string;
  hint?: string;
  children: React.ReactNode;
}) {
  return (
    <div className="flex min-h-11 flex-wrap items-center justify-between gap-x-4 gap-y-2 px-1 py-2">
      <div className="text-sm text-foreground">
        {label}
        {hint ? <div className="mt-0.5 text-xs text-muted-foreground">{hint}</div> : null}
      </div>
      <div className="flex items-center gap-2">{children}</div>
    </div>
  );
}

/** 数字属性按 step 决定小数位：0.1/0.05 → 1~2 位。 */
function fractionDigits(step?: number): number {
  if (!step) return 0;
  const text = String(step);
  const dot = text.indexOf(".");
  return dot === -1 ? 0 : text.length - dot - 1;
}

export function RoleStyleControls({
  role,
  value,
  onSetProp,
  onSetProps,
  defaultOverrides,
}: {
  role: ReadingRole;
  value: RoleStyle;
  onSetProp: (prop: RoleStyleKey, value: unknown) => void;
  /** 原子批量写入（字体模式 + 中/英字体需要同时改多个属性时用）。 */
  onSetProps: (updates: Partial<Record<RoleStyleKey, unknown>>) => void;
  /** 随全局字号变化的动态默认值（覆盖 ROLE_DEFAULTS 中同类项）。 */
  defaultOverrides?: Partial<Record<RoleStyleKey, RoleDefaultValue>>;
}) {
  const { t } = useTranslation();
  const showLineNumbers = useUISettingKey("showLineNumbers");
  const { setShowLineNumbers } = useUISettingActions();
  const { props, defs } = getRoleDef(role);
  const defaults = { ...(ROLE_DEFAULTS[role] ?? {}), ...(defaultOverrides ?? {}) };

  const renderControl = (prop: RoleStyleKey) => {
    const def = defs[prop];
    const current = (value as Record<string, unknown>)[prop];
    const propLabel = t(`appearance_reading.role_prop_${prop}`);

    if (def.type === "color") {
      return (
        <EntryColorPicker
          value={typeof current === "string" ? current : ""}
          onChange={(hex) => onSetProp(prop, hex)}
          label={propLabel}
          followLabel={t("appearance_reading.entry_color_follow_default")}
          resetLabel={t("appearance_reading.entry_color_follow_default")}
        />
      );
    }

    if (def.type === "boolean") {
      // 未设置时显示该属性的真实默认（如链接默认有下划线、图片默认有阴影），
      // 而不是一律显示「关」——否则「恢复默认」看起来像把开关关掉了。
      const booleanValue =
        typeof current === "boolean"
          ? current
          : typeof defaults[prop] === "boolean"
            ? (defaults[prop] as boolean)
            : false;
      return (
        <SegmentedControl
          className="shrink-0"
          value={booleanValue ? "on" : "off"}
          onValueChange={(next) => onSetProp(prop, next === "on")}
          options={[
            { value: "off", label: t("appearance_view.off") },
            { value: "on", label: t("appearance_view.on") },
          ]}
        />
      );
    }

    if (def.type === "enum") {
      const values = def.values ?? [];
      const enumDefault =
        typeof defaults[prop] === "string" ? (defaults[prop] as string) : values[0] ?? "";
      return (
        <SegmentedControl
          className="shrink-0"
          value={typeof current === "string" ? current : enumDefault}
          onValueChange={(next) => onSetProp(prop, next)}
          options={values.map((v) => ({
            value: v,
            label: t(`appearance_reading.role_enum_${prop}_${v}`),
          }))}
        />
      );
    }

    const digits = fractionDigits(def.step);
    // 未显式设置时，控件直接显示该属性的默认数值（而不是留空）；
    // 这样 + / - 从默认值起算（如圆角默认 4，点 + 变 5），「恢复默认」也只是清掉覆盖、回到这里。
    const numericDefault = typeof defaults[prop] === "number" ? defaults[prop] : undefined;
    const numericValue = typeof current === "number" ? current : numericDefault;
    return (
      <NumberField
        value={numericValue}
        minValue={def.min}
        maxValue={def.max}
        step={def.step ?? 1}
        formatOptions={{ minimumFractionDigits: digits, maximumFractionDigits: digits }}
        onChange={(next) => {
          const num = Number(next);
          onSetProp(prop, Number.isFinite(num) ? num : undefined);
        }}
        className="w-40"
      >
        <Label className="sr-only">{propLabel}</Label>
        <NumberField.Group>
          <NumberField.DecrementButton>-</NumberField.DecrementButton>
          <NumberField.Input
            placeholder={
              typeof defaults[prop] === "number"
                ? String(defaults[prop])
                : t("appearance_reading.role_unset")
            }
          />
          <NumberField.IncrementButton>+</NumberField.IncrementButton>
        </NumberField.Group>
      </NumberField>
    );
  };

  return (
    <div className="divide-y divide-border/50 rounded-xl border border-border/60 px-2">
      {props.map((prop) => {
        if (prop === "fontFamilyCjk") return null;
        if (prop === "fontFamily") {
          const applyFontPair = (next: {
            fontFamily: string;
            fontFamilyCjk?: string;
          }) => {
            const updates: Partial<Record<RoleStyleKey, unknown>> = {
              fontFamily: next.fontFamily || undefined,
              fontFamilyCjk: next.fontFamilyCjk,
            };
            onSetProps(updates);
          };
          return (
            <div key={prop} className="px-1 py-2.5">
              <FontPairSelector
                label={t("appearance_reading.role_prop_fontFamily")}
                value={{
                  fontFamily:
                    typeof value.fontFamily === "string"
                      ? value.fontFamily
                      : undefined,
                  fontFamilyCjk: value.fontFamilyCjk,
                }}
                onChange={applyFontPair}
              />
            </div>
          );
        }
        const current = (value as Record<string, unknown>)[prop];
        // 只有真正改过（值存在且不同于该属性当前真实默认）才显示单独的重置按钮：
        // 正文的字号/行高/字重等会由旧扁平键回填进 effectiveStyle，未修改时不能误判为已覆盖。
        // 正文的字号/行高/字重走旧扁平键，resolveRoleDefaults 为了控件显示会跟随当前
        // 正文字号返回「当前基准」，不能拿它判断是否改过；这里以 ROLE_DEFAULTS 的
        // 初始默认（16 / 1.8 / 400）为准。其余角色仍按动态默认比较。
        const compareDefault =
          role === "body" ? (ROLE_DEFAULTS.body?.[prop] ?? defaults[prop]) : defaults[prop];
        const hasDefault = compareDefault !== undefined;
        const isSet =
          current !== undefined &&
          current !== null &&
          current !== "" &&
          (!hasDefault || current !== compareDefault);
        return (
          <RolePropRow
            key={prop}
            label={t(`appearance_reading.role_prop_${prop}`)}
            hint={
              prop === "fontWeight" || prop === "headerFontWeight"
                ? t("appearance_reading.role_prop_fontWeight_hint")
                : undefined
            }
          >
            <div className="flex items-center gap-1">
              {renderControl(prop)}
              {isSet ? (
                <Button
                  size="sm"
                  variant="ghost"
                  isIconOnly
                  aria-label={t("appearance_reading.role_reset")}
                  onPress={() => onSetProp(prop, undefined)}
                >
                  <RotateCcw className="size-3.5" />
                </Button>
              ) : null}
            </div>
          </RolePropRow>
        );
      })}
      {role === "code" ? (
        <RolePropRow label={t("appearance_reading.code_line_numbers")}>
          <SegmentedControl
            className="shrink-0"
            value={showLineNumbers ? "on" : "off"}
            onValueChange={(value) => setShowLineNumbers(value === "on")}
            options={[
              { value: "off", label: t("appearance_view.off") },
              { value: "on", label: t("appearance_view.on") },
            ]}
          />
        </RolePropRow>
      ) : null}
    </div>
  );
}
