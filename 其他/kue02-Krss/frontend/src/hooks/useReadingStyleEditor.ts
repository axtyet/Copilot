import { useCallback, useMemo } from "react";
import { setUISetting, useUISettingKey } from "@/hooks/useUISettings";
import {
  resolveReadingStyle,
  type LegacyEntryFlat,
  type ReadingRole,
  type ReadingStyleSettings,
  type RoleStyle,
  type RoleStyleKey,
} from "@/lib/reading-style";

/**
 * 读写 `readingStyle`（按角色样式表）的统一入口。
 *
 * 设置页与正文就地编辑都用它，保证「空值即删除该属性、角色为空即删除该角色」
 * 的语义只有一处实现，避免两套写入逻辑漂移。
 *
 * 正文 / 加粗两个角色特殊：设置页「阅读与列表」里的字号/行高/字体/颜色等
 * 仍写在旧的扁平键（entry*），`resolveReadingStyle` 是「readingStyle 显式值
 * 优先、缺的再用旧键填」。若就地编辑也往 `readingStyle.body/strong` 写同名字段，
 * 就会把设置页的旧控件"冻结"（设置了也不生效）。所以这里对这两个角色中
 * 「旧键已有对应项」的属性，统一写回旧键，保证只有一处真实来源。
 */
const DEFAULT_ENTRY_FONT_SIZE = 16;
const DEFAULT_ENTRY_LINE_HEIGHT = 1.8;
const DEFAULT_ENTRY_FONT_WEIGHT = 400;

const BODY_LEGACY_KEYS: Partial<Record<RoleStyleKey, keyof LegacyEntryFlat>> = {
  fontFamily: "entryFontFamily",
  fontSize: "entryFontSize",
  fontWeight: "entryFontWeight",
  lineHeight: "entryLineHeight",
  color: "entryFontColor",
};

const STRONG_LEGACY_KEYS: Partial<Record<RoleStyleKey, keyof LegacyEntryFlat>> = {
  color: "entryBoldFontColor",
};

function legacyDefault(key: keyof LegacyEntryFlat): string | number {
  switch (key) {
    case "entryFontSize":
      return DEFAULT_ENTRY_FONT_SIZE;
    case "entryLineHeight":
      return DEFAULT_ENTRY_LINE_HEIGHT;
    case "entryFontWeight":
      return DEFAULT_ENTRY_FONT_WEIGHT;
    default:
      return "";
  }
}

export function useReadingStyleEditor() {
  const raw = useUISettingKey("readingStyle") as ReadingStyleSettings | undefined;
  const ff = (useUISettingKey("entryFontFamily") as string) ?? "";
  const fs = (useUISettingKey("entryFontSize") as number) ?? DEFAULT_ENTRY_FONT_SIZE;
  const lh = (useUISettingKey("entryLineHeight") as number) ?? DEFAULT_ENTRY_LINE_HEIGHT;
  const fw = (useUISettingKey("entryFontWeight") as number) ?? DEFAULT_ENTRY_FONT_WEIGHT;
  const fc = (useUISettingKey("entryFontColor") as string) ?? "";
  const bc = (useUISettingKey("entryBoldFontColor") as string) ?? "";

  const readingStyle: ReadingStyleSettings = useMemo(() => raw ?? {}, [raw]);
  // 旧扁平键（body / strong 的基础样式来源），读取以便计算"生效值"。
  const legacy: LegacyEntryFlat = useMemo(
    () => ({
      entryFontFamily: ff,
      entryFontSize: fs,
      entryLineHeight: lh,
      entryFontWeight: fw,
      entryFontColor: fc,
      entryBoldFontColor: bc,
    }),
    [ff, fs, lh, fw, fc, bc],
  );

  // 供 UI 展示的"生效值"：readingStyle 显式值优先，缺的由旧键补（与线上一致）。
  const effectiveStyle: ReadingStyleSettings = resolveReadingStyle(readingStyle, legacy);

  const legacyCovered = (role: ReadingRole, prop: RoleStyleKey): boolean => {
    if (role === "body") return prop in BODY_LEGACY_KEYS;
    if (role === "strong") return prop in STRONG_LEGACY_KEYS;
    return false;
  };

  /** 批量写多个属性（同一事件里改字体模式+中/英字体时必须原子更新，避免闭包互相覆盖）。 */
  const setProps = useCallback(
    (role: ReadingRole, updates: Partial<Record<RoleStyleKey, unknown>>) => {
      const entries = Object.entries(updates) as [RoleStyleKey, unknown][];
      if (entries.length === 0) return;

      let nextStyle: ReadingStyleSettings = readingStyle;
      let styleChanged = false;
      const legacyUpdates: Partial<Record<keyof LegacyEntryFlat, string | number>> = {};

      const updateRole = (mutator: (current: RoleStyle) => void) => {
        const current: RoleStyle = { ...(nextStyle[role] ?? {}) };
        mutator(current);
        nextStyle = { ...nextStyle };
        if (Object.keys(current).length > 0) nextStyle[role] = current;
        else delete nextStyle[role];
        styleChanged = true;
      };

      for (const [prop, value] of entries) {
        if (legacyCovered(role, prop)) {
          const key = (role === "body" ? BODY_LEGACY_KEYS : STRONG_LEGACY_KEYS)[
            prop
          ] as keyof LegacyEntryFlat;
          const empty = value === undefined || value === null || value === "";
          // 旧键已接管该属性；若历史数据里 readingStyle 还残留同名字段（resolve 会优先它），
          // 顺手清掉，避免它盖住刚写入的旧键。
          const own = nextStyle[role];
          if (own && prop in own) {
            updateRole((current) => {
              delete current[prop];
            });
          }
          legacyUpdates[key] = (empty ? legacyDefault(key) : value) as string | number;
          continue;
        }
        // fontFamilyCjk 的 "" 是显式语义「中文跟随主题」，不能当未设置删掉；
        // undefined 才是「与英文字体同一字体」（删除该字段）。
        const isDelete =
          value === undefined ||
          value === null ||
          (value === "" && prop !== "fontFamilyCjk");
        updateRole((current) => {
          if (isDelete) {
            delete current[prop];
          } else {
            (current as Record<string, unknown>)[prop] = value;
          }
        });
      }

      if (styleChanged) setUISetting("readingStyle", nextStyle);
      for (const [key, value] of Object.entries(legacyUpdates)) {
        setUISetting(key as keyof LegacyEntryFlat, value);
      }
    },
    [readingStyle],
  );

  const setProp = useCallback(
    (role: ReadingRole, prop: RoleStyleKey, value: unknown) => {
      setProps(role, { [prop]: value } as Partial<Record<RoleStyleKey, unknown>>);
    },
    [setProps],
  );

  const resetRole = useCallback(
    (role: ReadingRole) => {
      // 先清旧键（body / strong 的旧控件恢复默认）……
      if (role === "body") {
        for (const key of Object.values(BODY_LEGACY_KEYS)) {
          setUISetting(key as keyof LegacyEntryFlat, legacyDefault(key as keyof LegacyEntryFlat));
        }
      } else if (role === "strong") {
        setUISetting("entryBoldFontColor", "");
      }
      // ……再清 readingStyle 里该角色剩下的扩展属性。
      const next: ReadingStyleSettings = { ...readingStyle };
      delete next[role];
      setUISetting("readingStyle", next);
    },
    [readingStyle],
  );

  /** 该角色是否已有"非默认"设置（用于决定「恢复默认」是否可点）。 */
  const hasRoleOverride = useCallback(
    (role: ReadingRole): boolean => {
      const own = readingStyle[role];
      if (own && Object.keys(own).length > 0) return true;
      if (role === "body") {
        return (
          legacy.entryFontFamily !== "" ||
          legacy.entryFontSize !== DEFAULT_ENTRY_FONT_SIZE ||
          legacy.entryLineHeight !== DEFAULT_ENTRY_LINE_HEIGHT ||
          legacy.entryFontWeight !== DEFAULT_ENTRY_FONT_WEIGHT ||
          legacy.entryFontColor !== ""
        );
      }
      if (role === "strong") return legacy.entryBoldFontColor !== "";
      return false;
    },
    [readingStyle, legacy],
  );

  /** 是否任意角色有覆盖（决定「全部恢复默认」是否可点）。 */
  const hasAnyOverride = useMemo(() => {
    if (Object.keys(readingStyle).length > 0) return true;
    return (
      legacy.entryFontFamily !== "" ||
      legacy.entryFontSize !== DEFAULT_ENTRY_FONT_SIZE ||
      legacy.entryLineHeight !== DEFAULT_ENTRY_LINE_HEIGHT ||
      legacy.entryFontWeight !== DEFAULT_ENTRY_FONT_WEIGHT ||
      legacy.entryFontColor !== "" ||
      legacy.entryBoldFontColor !== ""
    );
  }, [readingStyle, legacy]);

  /**
   * 全部恢复默认：清空 readingStyle，并把 body / strong 接管的旧扁平键写回默认。
   * 连写多个键不会弹多次「已保存」——App 侧 onSaved 有 700ms 防抖。
   */
  const resetAll = useCallback(() => {
    for (const key of Object.values(BODY_LEGACY_KEYS)) {
      setUISetting(key as keyof LegacyEntryFlat, legacyDefault(key as keyof LegacyEntryFlat));
    }
    for (const key of Object.values(STRONG_LEGACY_KEYS)) {
      setUISetting(key as keyof LegacyEntryFlat, legacyDefault(key as keyof LegacyEntryFlat));
    }
    setUISetting("readingStyle", {});
  }, []);

  return {
    readingStyle,
    effectiveStyle,
    setProp,
    setProps,
    resetRole,
    hasRoleOverride,
    hasAnyOverride,
    resetAll,
  };
}
