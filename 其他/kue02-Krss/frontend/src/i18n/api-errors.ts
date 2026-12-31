import en from "../../public/locales/en/common.json";
import zh from "../../public/locales/zh/common.json";

/**
 * 非 React 模块（api/request 兜底）用的轻量 i18n 读取：复用 common.json 的 api_errors 词条，
 * 按 krss-lang 当前用户语言取文案。不 import i18n 实例，避免在断网/测试里拉起
 * react-i18next 初始化，也避免单测 mock react-i18next 时互相牵连。
 */
export type ApiErrorKey = keyof typeof zh.api_errors;

function readLang(): "zh" | "en" {
  try {
    return localStorage.getItem("krss-lang") === "en" ? "en" : "zh";
  } catch {
    return "zh";
  }
}

export function apiErrorMessage(
  key: ApiErrorKey,
  params?: Record<string, string | number>,
): string {
  const table = readLang() === "en" ? en.api_errors : zh.api_errors;
  let message: string = table[key];
  if (params) {
    for (const [name, value] of Object.entries(params)) {
      message = message.replaceAll(`{{${name}}}`, String(value));
    }
  }
  return message;
}
