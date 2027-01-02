import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { PluginDiagnosticsDialog } from "./PluginDiagnosticsDialog";
import type { PluginDiagnostics, PluginMeta } from "./types";

const fetchMock = vi.hoisted(() => vi.fn());
const writeTextMock = vi.hoisted(() => vi.fn<(text: string) => Promise<void>>());

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string, params?: Record<string, string>) =>
    params ? `${key}:${Object.values(params).join("/")}` : key }),
}));
vi.mock("./api", () => ({
  fetchPluginDiagnostics: (...args: unknown[]) => fetchMock(...args),
}));

const plugin: PluginMeta = {
  id: "bilicomments",
  name: "Bili 评论",
  description: "",
  version: "1.0.0",
  builtin: false,
  enabled: true,
  transport: "http",
  actions: [],
  sections: [],
};

function baseDiagnostics(overrides: Partial<PluginDiagnostics> = {}): PluginDiagnostics {
  return {
    generatedAt: "2026-12-31T00:00:00Z",
    hostVersion: "1.4.9",
    sdkVersion: "0.1.7",
    plugin: { id: "bilicomments", name: "Bili 评论", version: "1.0.0", builtin: false, enabled: true, transport: "http", reviewed: true },
    runtime: { running: true, restarts: 0, crashed: false },
    compatibility: { compatible: true },
    permissions: { declared: [], granted: [], missing: [], unknown: [], hostsDeclared: [], hostsGranted: [], hostsMissing: [] },
    replaces: { declared: [], granted: [], unknown: [] },
    dependencies: [],
    storage: { installSizeBytes: 100, dataDirBytes: 200 },
    logTail: "",
    logTruncated: false,
    ...overrides,
  };
}

function renderDialog() {
  return render(<PluginDiagnosticsDialog plugin={plugin} onClose={() => {}} />);
}

describe("PluginDiagnosticsDialog 问题与原因区", () => {
  beforeEach(() => {
    fetchMock.mockReset();
    Object.defineProperty(window.navigator, "clipboard", {
      value: { writeText: writeTextMock },
      configurable: true,
    });
  });

  afterEach(() => {
    cleanup();
    vi.clearAllMocks();
  });

  it("有 issues：逐条渲染本地化原因 + 次级信息，未知 code 也不崩", async () => {
    fetchMock.mockResolvedValue(
      baseDiagnostics({
        issues: [
          {
            scope: "permission",
            subject: "评论区",
            code: "permission.missing",
            severity: "error",
            params: { permission: "feeds:write" },
          },
          {
            scope: "icon",
            code: "future.unknown",
            severity: "warning",
            params: { where: "card" },
          },
        ],
      }),
    );
 renderDialog();

    await waitFor(() =>
      expect(screen.getByText("plugins.diag_code_permission_missing:feeds:write")).toBeTruthy(),
    );
    expect(screen.getByText("plugins.diag_scope_permission · 评论区")).toBeTruthy();
    expect(screen.getByText("plugins.diag_code_unknown:future.unknown")).toBeTruthy();
    expect(screen.getByText("where=card")).toBeTruthy();
  });

  it("issues 为空数组：展示克制空态文案", async () => {
    fetchMock.mockResolvedValue(baseDiagnostics({ issues: [] }));
    renderDialog();
    await waitFor(() => expect(screen.getByText("plugins.diag_issues_empty")).toBeTruthy());
  });

  it("旧响应缺省 issues 字段：不崩，按空态展示", async () => {
    fetchMock.mockResolvedValue(baseDiagnostics());
    renderDialog();
    await waitFor(() => expect(screen.getByText("plugins.diag_issues_empty")).toBeTruthy());
  });

  it("复制 / 下载 JSON 自动带上 issues", async () => {
    const issues = [
      { scope: "area", code: "area.dropped", severity: "warning", params: { area: "entry.detail.footer", detail: "（已归一）" } },
    ];
    fetchMock.mockResolvedValue(baseDiagnostics({ issues }));
    renderDialog();

    await waitFor(() => expect(screen.getByText("plugins.diag_issues")).toBeTruthy());
    fireEvent.click(screen.getByText("plugins.diag_copy"));

    await waitFor(() => expect(writeTextMock).toHaveBeenCalled());
    const written = JSON.parse(writeTextMock.mock.calls[0]![0]) as PluginDiagnostics;
    expect(written.issues).toEqual(issues);
  });
});
