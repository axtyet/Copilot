import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { DataControl } from "./DataControl";

const backupApi = vi.hoisted(() => ({
  exportFullBackup: vi.fn(),
  importFullBackup: vi.fn(),
  importSettings: vi.fn(),
}));

const queryClientMock = vi.hoisted(() => ({
  invalidateQueries: vi.fn(),
  setQueryData: vi.fn(),
}));

const cacheData = vi.hoisted(() => ({
  entryRetentionDays: 30,
  tombstoneRetentionDays: 180,
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

vi.mock("@tanstack/react-query", () => ({
  useQuery: () => ({ data: cacheData }),
  useQueryClient: () => queryClientMock,
}));

vi.mock("@/components/settings/tabs/MCPOutboundSection", () => ({
  MCPOutboundSection: () => null,
}));
vi.mock("@/components/settings/tabs/OfflineReadingSection", () => ({
  OfflineReadingSection: () => null,
}));

vi.mock("@/lib/settings-sync", () => ({
  pullSettingsFromServer: vi.fn(),
}));

vi.mock("@/api", () => ({
  startImportOPML: vi.fn(),
  watchImportStatus: vi.fn(() => vi.fn()),
  cancelImportOPML: vi.fn(),
  exportOPML: vi.fn(),
  exportSettings: vi.fn(),
  importSettings: backupApi.importSettings,
  exportFullBackup: backupApi.exportFullBackup,
  importFullBackup: backupApi.importFullBackup,
  getCacheSettings: vi.fn(),
  updateCacheSettings: vi.fn(async (value: unknown) => value),
  clearAICache: vi.fn(),
  clearAnubisCookies: vi.fn(),
  clearIconCache: vi.fn(),
  clearReadabilityCache: vi.fn(),
  clearEntryCache: vi.fn(),
}));

const SECTION_KEYS = [
  "subscriptions",
  "settings",
  "credentials",
  "plugins",
  "mcp",
] as const;

function sectionOption(section: (typeof SECTION_KEYS)[number]) {
  const label = `data_control.backup_section_${section}`;
  return screen.getByRole("checkbox", { name: label });
}

function dropdownButtons() {
  const panel = screen.getByTestId("backup-dropdown");
  return [...panel.querySelectorAll("button")] as HTMLButtonElement[];
}

describe("DataControl 备份与恢复", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    backupApi.exportFullBackup.mockResolvedValue({});
    backupApi.importFullBackup.mockResolvedValue({
      foldersCreated: 0,
      foldersSkipped: 0,
      feedsCreated: 0,
      feedsSkipped: 0,
      settingsApplied: 0,
      pluginsApplied: 0,
      mcpServersCreated: 0,
      mcpServersSkipped: 0,
    });
  });

  it("导出备份先打开分区选择弹层，默认勾选订阅/设置/插件/MCP，不含凭证", async () => {
    render(<DataControl />);

    fireEvent.click(screen.getByText("data_control.backup_sections"));

    const panel = await screen.findByTestId("backup-dropdown");
    const checkboxes = panel.querySelectorAll('[role="checkbox"]');
    expect(checkboxes).toHaveLength(SECTION_KEYS.length);

    expect(sectionOption("subscriptions").getAttribute("aria-checked") === "true").toBe(true);
    expect(sectionOption("settings").getAttribute("aria-checked") === "true").toBe(true);
    expect(sectionOption("credentials").getAttribute("aria-checked") === "true").toBe(false);
    expect(sectionOption("plugins").getAttribute("aria-checked") === "true").toBe(true);
    expect(sectionOption("mcp").getAttribute("aria-checked") === "true").toBe(true);

    // 未勾选凭证时不展示明文警告
    expect(screen.queryByText("data_control.backup_credentials_warning")).toBeNull();
  });

  it("勾选敏感凭证后出现警告，强确认后按所选分区导出", async () => {
    render(<DataControl />);

    fireEvent.click(screen.getByText("data_control.backup_sections"));
    await screen.findByTestId("backup-dropdown");

    fireEvent.click(sectionOption("credentials"));
    expect(sectionOption("credentials").getAttribute("aria-checked") === "true").toBe(true);
    expect(screen.getByText("data_control.backup_credentials_warning")).toBeTruthy();

    // 分区弹层确认 → 勾了凭证再走一次强确认
    const optionsConfirm = dropdownButtons().find((button) =>
      button.textContent?.includes("data_control.export"),
    );
    expect(optionsConfirm).not.toBeNull();
    fireEvent.click(optionsConfirm!);

    await screen.findByText("data_control.backup_export_confirm_title");
    const strongConfirm = [...screen
      .getByRole("alertdialog")
      .querySelectorAll("button")].find(
      (button) => button.textContent?.includes("data_control.backup_export_confirm"),
    );
    fireEvent.click(strongConfirm!);

    await waitFor(() =>
      expect(backupApi.exportFullBackup).toHaveBeenCalledWith([
        "subscriptions",
        "settings",
        "credentials",
        "plugins",
        "mcp",
      ]),
    );
  });

  it("不勾凭证时在分区弹层确认后直接导出", async () => {
    render(<DataControl />);

    fireEvent.click(screen.getByText("data_control.backup_sections"));
    await screen.findByTestId("backup-dropdown");

    const optionsConfirm = dropdownButtons().find((button) =>
      button.textContent?.includes("data_control.export"),
    );
    fireEvent.click(optionsConfirm!);

    await waitFor(() =>
      expect(backupApi.exportFullBackup).toHaveBeenCalledWith([
        "subscriptions",
        "settings",
        "plugins",
        "mcp",
      ]),
    );
    // 不弹敏感凭证强确认
    expect(
      screen.queryByText("data_control.backup_export_confirm_title"),
    ).toBeNull();
  });
});
