/**
 * 宿主认识的结果类型（`parseActionResult` 会解析的 kind）。
 *
 * 单独放一个模块：`action-result.tsx` 只导出组件，react-refresh 不喜欢同一文件里
 * 既导出组件又导出别的东西（审查 P2-3「K0 别新增」）。
 */
export const KNOWN_RESULT_KINDS = [
  "toast",
  "inline",
  "dialog",
  "pageModal",
  "qr",
  "preview",
  "review",
  "hostOps",
  "files",
] as const;
