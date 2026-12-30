/**
 * 离线阅读（issue #25）的设备本地设置。
 *
 * 设计取舍（计划已定）：
 * - 纯设备级偏好，不进服务端同步（换设备不携带缓存策略）；
 * - 默认关闭，用户显式开启；
 * - 所有数值取值都在固定选项表里，读出来做范围兜底，非法值回落默认值；
 * - 模块不依赖浏览器独有 API 之外的东西，纯逻辑部分（normalize）可在 jsdom 单测里直接跑。
 */

import {
  readLocalValue,
  writeLocalValue,
} from "@/lib/settings-storage";

/** 本地存储键（与计划一致：`krss_offline_cache_settings`）。 */
const SETTINGS_KEY = "krss_offline_cache_settings";

export interface OfflineCacheSettings {
  /** 是否启用离线阅读（默认关闭）。 */
  enabled: boolean;
  /** 正文 / 列表保留天数：只缓存发布时间在最近 N 天内的条目。 */
  retentionDays: number;
  /** 最多缓存篇数（条目详情 + 正文）。 */
  maxEntries: number;
  /** 离线缓存总预算（MB）：API 缓存 + 图片缓存合计。 */
  maxMB: number;
}

/** 保留天数可选项（计划 §子树 C）。 */
export const RETENTION_DAY_OPTIONS = [7, 14, 30, 60, 90] as const;
/** 最多缓存篇数可选项。 */
export const MAX_ENTRIES_OPTIONS = [100, 200, 500, 1000] as const;
/** 空间上限（MB）可选项。 */
export const MAX_MB_OPTIONS = [100, 200, 500, 1000] as const;

/** 默认值：关闭、30 天、200 篇、200 MB。 */
export const DEFAULT_OFFLINE_SETTINGS: OfflineCacheSettings = {
  enabled: false,
  retentionDays: 30,
  maxEntries: 200,
  maxMB: 200,
};

function pickOption(
  value: unknown,
  options: readonly number[],
  fallback: number,
): number {
  if (typeof value !== "number" || !Number.isFinite(value)) return fallback;
  const int = Math.trunc(value);
  return options.includes(int) ? int : fallback;
}

/**
 * 把任意来源（localStorage 原始 JSON、服务端残留、测试夹具）规范化成合法设置。
 * 不在选项表里的数值回落默认值；`enabled` 非布尔按 false 处理。
 */
export function normalizeOfflineSettings(raw: unknown): OfflineCacheSettings {
  if (typeof raw !== "object" || raw === null) return { ...DEFAULT_OFFLINE_SETTINGS };
  const candidate = raw as Record<string, unknown>;
  return {
    enabled: candidate.enabled === true,
    retentionDays: pickOption(
      candidate.retentionDays,
      RETENTION_DAY_OPTIONS,
      DEFAULT_OFFLINE_SETTINGS.retentionDays,
    ),
    maxEntries: pickOption(
      candidate.maxEntries,
      MAX_ENTRIES_OPTIONS,
      DEFAULT_OFFLINE_SETTINGS.maxEntries,
    ),
    maxMB: pickOption(
      candidate.maxMB,
      MAX_MB_OPTIONS,
      DEFAULT_OFFLINE_SETTINGS.maxMB,
    ),
  };
}

/** 读取当前设备设置（localStorage 缺失 / 损坏 / 越界时回落默认值）。 */
export function readOfflineCacheSettings(): OfflineCacheSettings {
  const raw = readLocalValue({ key: SETTINGS_KEY });
  if (raw === null) return { ...DEFAULT_OFFLINE_SETTINGS };
  try {
    return normalizeOfflineSettings(JSON.parse(raw));
  } catch {
    return { ...DEFAULT_OFFLINE_SETTINGS };
  }
}

/**
 * 保存设置：与当前值合并后规范化再落盘。
 * 返回落盘后的规范化值（调用方据此刷新本地状态）。
 */
export function saveOfflineCacheSettings(
  patch: Partial<OfflineCacheSettings>,
): OfflineCacheSettings {
  const merged = { ...readOfflineCacheSettings(), ...patch };
  const normalized = normalizeOfflineSettings(merged);
  writeLocalValue({ key: SETTINGS_KEY }, JSON.stringify(normalized));
  return normalized;
}

/** 供其它模块在登出 / 跨账号清理时复位本地偏好（不删除 localStorage 键本身，只写默认值）。 */
export function resetOfflineCacheSettings(): OfflineCacheSettings {
  writeLocalValue({ key: SETTINGS_KEY }, JSON.stringify(DEFAULT_OFFLINE_SETTINGS));
  return { ...DEFAULT_OFFLINE_SETTINGS };
}

