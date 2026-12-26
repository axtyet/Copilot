import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

function loadLocale(lang: "zh" | "en"): unknown {
  return JSON.parse(
    readFileSync(resolve(process.cwd(), "public/locales", lang, "common.json"), "utf8"),
  );
}

function flatten(value: unknown, prefix = ""): Record<string, unknown> {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    return { [prefix]: value };
  }
  const out: Record<string, unknown> = {};
  for (const [key, child] of Object.entries(value)) {
    const path = prefix ? `${prefix}.${key}` : key;
    Object.assign(out, flatten(child, path));
  }
  return out;
}

const zhFlat = flatten(loadLocale("zh"));
const enFlat = flatten(loadLocale("en"));

describe("设置页第六批 i18n", () => {
  it("中英 key 集合完全一致", () => {
    expect(Object.keys(zhFlat).sort()).toEqual(Object.keys(enFlat).sort());
  });

  it("已清理不再使用的旧设置 key", () => {
    const removed = [
      "theme.files.label",
      "theme.files.import_label",
      "theme.files.import_hint",
      "theme.files.import_button",
      "ai_settings.behavior_group_content",
      "ai_settings.behavior_group_model",
      "ai_settings.behavior_group_quality",
      "ai_settings.translate_channel_manage",
      "ai_settings.translate_channel_drag",
      "ai_settings.translate_channel_up",
      "ai_settings.translate_channel_down",
      "ai_settings.translate_channel_separator",
      "ai_settings.translate_channels_summary_none",
      "settings.appearance_categories_summary",
      "settings.appearance_categories_manage",
      "appearance_reading.entry_toolbar_summary",
      "appearance_reading.entry_toolbar_row_hint",
      "appearance_reading.entry_toolbar_manage",
      "appearance_reading.group_performance",
      "appearance_reading.reduce_motion",
      "appearance_reading.reduce_motion_deprecation",
      "appearance_reading.reduce_motion_deprecation_link",
      "appearance_reading.reduce_motion_deprecation_suffix",
    ];
    for (const key of removed) {
      expect(zhFlat).not.toHaveProperty(key);
      expect(enFlat).not.toHaveProperty(key);
    }
  });

  it("第六批新增文案中英成对存在", () => {
    const added = [
      "theme.import.button",
      "theme.import.button_hint",
      "appearance_shape.title",
      "appearance_shape.description",
      "settings.basic",
      "feeds.search_placeholder",
      "feeds.no_matches",
      "data_control.import_export_group",
      "data_control.import_export_group_desc",
      "data_control.clear_cache_desc",
      "about.group_title",
      "appearance_reading.font_mode_label",
      "ai_settings.behavior_section",
      "ai_settings.behavior_group_summary",
      "ai_settings.behavior_group_translate",
      "appearance_reading.entry_toolbar_place_toolbar_hint",
      "appearance_reading.entry_toolbar_place_more_hint",
      "appearance_reading.entry_toolbar_place_hidden_hint",
      "appearance_reading.entry_toolbar_empty",
      "appearance_reading.entry_toolbar_unsaved_title",
      "appearance_reading.entry_toolbar_unsaved_description",
      "appearance_reading.entry_toolbar_discard",
    ];
    for (const key of added) {
      expect(zhFlat[key]).toBeTruthy();
      expect(enFlat[key]).toBeTruthy();
    }
  });
});