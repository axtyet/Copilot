import { describe, expect, it } from "vitest";
import {
  describeDiagnosticIssue,
  normalizeDiagnosticIssues,
  type DiagnosticsTranslate,
} from "./diagnostic-issues";

/** 测试用 t：原样返回文案键，params 拼在后面便于断言占位值已带上。 */
const t: DiagnosticsTranslate = (key, params) =>
  params ? `${key}(${Object.entries(params).map(([k, v]) => `${k}=${v}`).join(",")})` : key;

describe("normalizeDiagnosticIssues（容错归一）", () => {
  it("缺省 / 非数组 / 脏条目都回落空数组，不抛错", () => {
    expect(normalizeDiagnosticIssues(undefined)).toEqual([]);
    expect(normalizeDiagnosticIssues(null)).toEqual([]);
    expect(normalizeDiagnosticIssues("nope")).toEqual([]);
    expect(normalizeDiagnosticIssues([null, 42, {}, { code: "" }])).toEqual([]);
  });

  it("保留合法条目，params 统一转字符串，缺省字段补默认", () => {
    const issues = normalizeDiagnosticIssues([
      {
        scope: "permission",
        subject: "feed.detail",
        code: "permission.missing",
        severity: "error",
        params: { permission: "feeds:write", count: 3 },
      },
      { code: "icon.missing", params: { icon: "bell", where: "card" } },
    ]);
    expect(issues).toEqual([
      {
        scope: "permission",
        subject: "feed.detail",
        code: "permission.missing",
        severity: "error",
        params: { permission: "feeds:write", count: "3" },
      },
      {
        scope: "",
        subject: undefined,
        code: "icon.missing",
        severity: "info",
        params: { icon: "bell", where: "card" },
      },
    ]);
  });
});

describe("describeDiagnosticIssue（code + params → 本地化文案）", () => {
  it("已知 code 映射到对应文案键并带上占位参数", () => {
    const resolved = describeDiagnosticIssue(
      { scope: "area", code: "area.unsupported", severity: "warning", params: { area: "entry.detail.footer" } },
      t,
    );
    expect(resolved.message).toBe("plugins.diag_code_area_unsupported(area=entry.detail.footer)");
    expect(resolved.detail).toBe("plugins.diag_scope_area");
    expect(resolved.severity).toBe("warning");
  });

  it("带 subject 时 detail 拼 scope · subject", () => {
    const resolved = describeDiagnosticIssue(
      { scope: "dependency", subject: "bilibili", code: "dependency.missing", severity: "error", params: { dependency: "bilibili" } },
      t,
    );
    expect(resolved.detail).toBe("plugins.diag_scope_dependency · bilibili");
  });

  it("未知 code 回退：展示未识别码与 params 摘要，不崩", () => {
    const resolved = describeDiagnosticIssue(
      { scope: "mystery", code: "future.unknown", severity: "warning", params: { x: "1", y: "2" } },
      t,
    );
    expect(resolved.message).toBe("plugins.diag_code_unknown(code=future.unknown)");
    expect(resolved.detail).toBe("x=1, y=2");
  });

  it("未知 severity 回落信息级", () => {
    const resolved = describeDiagnosticIssue(
      { scope: "icon", code: "icon.missing", severity: "fatal", params: { icon: "a", where: "b" } },
      t,
    );
    expect(resolved.severityKey).toBe("plugins.diag_severity_info");
  });

  it("后端约定的固定 code 全部映射到已知文案键，不走未知回退", () => {
    const fixedCodes: Array<[string, Record<string, string>]> = [
      ["area.unsupported", { area: "a" }],
      ["area.not_unified", { area: "a" }],
      ["area.dropped", { area: "a", detail: "d" }],
      ["permission.missing", { permission: "p" }],
      ["permission.unknown", { permission: "p" }],
      ["permission.host_missing", { host: "h" }],
      ["permission.network_without_hosts", {}],
      ["permission.cli_child_unmanaged", {}],
      ["replaces.unknown", { key: "k" }],
      ["compatibility.sdk_newer", { required: "1", current: "2" }],
      ["compatibility.host_older", { required: "1", current: "2" }],
      ["dependency.missing", { dependency: "d" }],
      ["dependency.disabled", { dependency: "d" }],
      ["capability.mismatch", { declared: "c", reported: "r" }],
      ["icon.missing", { icon: "i", where: "w" }],
    ];
    for (const [code, params] of fixedCodes) {
      const resolved = describeDiagnosticIssue(
        { scope: "x", code, severity: "info", params },
        t,
      );
      expect(resolved.message).not.toBe("plugins.diag_code_unknown(code=x)");
      expect(resolved.message.startsWith("plugins.diag_code_")).toBe(true);
    }
  });

  it("compatibility 两组码分别映射", () => {
    expect(
      describeDiagnosticIssue(
        { scope: "compatibility", code: "compatibility.sdk_newer", severity: "warning", params: { required: "1.2", current: "1.1" } },
        t,
      ).message,
    ).toBe("plugins.diag_code_sdk_newer(required=1.2,current=1.1)");
    expect(
      describeDiagnosticIssue(
        { scope: "compatibility", code: "compatibility.host_older", severity: "warning", params: { required: "1.5.0", current: "1.4.9" } },
        t,
      ).message,
    ).toBe("plugins.diag_code_host_older(required=1.5.0,current=1.4.9)");
  });
});
