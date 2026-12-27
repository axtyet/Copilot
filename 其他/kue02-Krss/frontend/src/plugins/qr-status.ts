import type { QrStatusMap, QrStatusValue } from "./types";

/**
 * 二维码状态工具（契约 v2 §4.4 qr 协议）。
 *
 * 插件可以在 `qr.statusMap` 里用自己的状态词（例如 `waiting`）并映射到宿主统一状态枚举；
 * 宿主**只认这一组枚举**，文案由宿主 i18n 按归一后的状态给出，插件也可以用轮询结果里的
 * `message` 覆盖。宿主核心不认识任何具体站点（不了解 bilibili / zhihu）。
 */
export const QR_STATUS_VALUES: readonly QrStatusValue[] = [
  "loading",
  "not_scanned",
  "scanned",
  "success",
  "expired",
  "risk_control",
  "error",
];

const QR_STATUS_SET = new Set<string>(QR_STATUS_VALUES);

/** 轮询到此即停止（成功 / 过期 / 错误是终态；风控可继续轮询等用户完成安全验证） */
export const TERMINAL_QR_STATUSES: readonly QrStatusValue[] = [
  "success",
  "expired",
  "risk_control",
  "error",
];

/**
 * 轮询是否应当停止。`risk_control` 不算停止态：知乎等站点在用户完成安全验证后
 * 同一二维码会继续返回 scanned/success，主树一直保留轮询才能自动回填 Cookie。
 */
export function isQrPollingTerminal(status: QrStatusValue): boolean {
  return isTerminalQrStatus(status) && status !== "risk_control";
}

export function isQrStatusValue(value: unknown): value is QrStatusValue {
  return typeof value === "string" && QR_STATUS_SET.has(value);
}

export function isQrStatusMap(value: unknown): value is QrStatusMap {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  return Object.values(value as Record<string, unknown>).every((item) => isQrStatusValue(item));
}

/** 把插件原始状态词归一成宿主状态枚举；无法识别时按 `error` 处理（避免白屏）。 */
export function normalizeQrStatus(raw: string, map?: QrStatusMap): QrStatusValue {
  const mapped = map?.[raw];
  if (mapped) return mapped;
  return isQrStatusValue(raw) ? raw : "error";
}

export function isTerminalQrStatus(status: QrStatusValue): boolean {
  return TERMINAL_QR_STATUSES.includes(status);
}
