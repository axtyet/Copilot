import { beforeEach, describe, expect, it } from "vitest";
import {
  DEFAULT_OFFLINE_SETTINGS,
  MAX_ENTRIES_OPTIONS,
  MAX_MB_OPTIONS,
  RETENTION_DAY_OPTIONS,
  normalizeOfflineSettings,
  readOfflineCacheSettings,
  resetOfflineCacheSettings,
  saveOfflineCacheSettings,
} from "./offline-cache-settings";

beforeEach(() => {
  localStorage.clear();
});

describe("offline-cache-settings 规范化", () => {
  it("空输入 / 非对象回落默认值（默认关闭）", () => {
    expect(normalizeOfflineSettings(undefined)).toEqual({
      ...DEFAULT_OFFLINE_SETTINGS,
    });
    expect(normalizeOfflineSettings(null)).toEqual({
      ...DEFAULT_OFFLINE_SETTINGS,
    });
    expect(normalizeOfflineSettings("x")).toEqual({
      ...DEFAULT_OFFLINE_SETTINGS,
    });
  });

  it("enabled 非 true 一律按 false", () => {
    expect(normalizeOfflineSettings({ enabled: 1 }).enabled).toBe(false);
    expect(normalizeOfflineSettings({ enabled: "yes" }).enabled).toBe(false);
    expect(normalizeOfflineSettings({ enabled: true }).enabled).toBe(true);
  });

  it("数值不在选项表里回落默认值", () => {
    const normalized = normalizeOfflineSettings({
      enabled: true,
      retentionDays: 21,
      maxEntries: 333,
      maxMB: 77,
    });
    expect(normalized.retentionDays).toBe(DEFAULT_OFFLINE_SETTINGS.retentionDays);
    expect(normalized.maxEntries).toBe(DEFAULT_OFFLINE_SETTINGS.maxEntries);
    expect(normalized.maxMB).toBe(DEFAULT_OFFLINE_SETTINGS.maxMB);
  });

  it("选项表里的值原样保留", () => {
    const normalized = normalizeOfflineSettings({
      enabled: true,
      retentionDays: RETENTION_DAY_OPTIONS[0],
      maxEntries: MAX_ENTRIES_OPTIONS[3],
      maxMB: MAX_MB_OPTIONS[2],
    });
    expect(normalized.retentionDays).toBe(RETENTION_DAY_OPTIONS[0]);
    expect(normalized.maxEntries).toBe(MAX_ENTRIES_OPTIONS[3]);
    expect(normalized.maxMB).toBe(MAX_MB_OPTIONS[2]);
  });

  it("非法类型（字符串 / NaN / 负数）回落默认值", () => {
    const normalized = normalizeOfflineSettings({
      retentionDays: "30",
      maxEntries: NaN,
      maxMB: -5,
    });
    expect(normalized).toEqual({ ...DEFAULT_OFFLINE_SETTINGS });
  });
});

describe("offline-cache-settings 读写", () => {
  it("localStorage 为空时返回默认值", () => {
    expect(readOfflineCacheSettings()).toEqual({ ...DEFAULT_OFFLINE_SETTINGS });
  });

  it("损坏的 JSON 回落默认值", () => {
    localStorage.setItem("krss_offline_cache_settings", "{oops");
    expect(readOfflineCacheSettings()).toEqual({ ...DEFAULT_OFFLINE_SETTINGS });
  });

  it("save 合并当前值并落盘，读出规范化结果", () => {
    const saved = saveOfflineCacheSettings({ enabled: true });
    expect(saved.enabled).toBe(true);
    expect(saved.retentionDays).toBe(DEFAULT_OFFLINE_SETTINGS.retentionDays);

    const second = saveOfflineCacheSettings({ maxMB: 1000 });
    expect(second.enabled).toBe(true);
    expect(second.maxMB).toBe(1000);

    const stored = JSON.parse(
      localStorage.getItem("krss_offline_cache_settings") ?? "{}",
    );
    expect(stored).toEqual(second);
  });

  it("save 时越界数值被兜底，不写脏值", () => {
    saveOfflineCacheSettings({ retentionDays: 2, maxEntries: 50 });
    const after = readOfflineCacheSettings();
    expect(after.retentionDays).toBe(DEFAULT_OFFLINE_SETTINGS.retentionDays);
    expect(after.maxEntries).toBe(DEFAULT_OFFLINE_SETTINGS.maxEntries);
  });

  it("reset 复位为默认值", () => {
    saveOfflineCacheSettings({ enabled: true, maxMB: 500 });
    resetOfflineCacheSettings();
    expect(readOfflineCacheSettings()).toEqual({
      ...DEFAULT_OFFLINE_SETTINGS,
    });
  });
});
