import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { BiliCommentsSettingsSection } from "./BiliCommentsSettingsSection";

const mocks = vi.hoisted(() => ({
  fetchPluginSettings: vi.fn(),
  savePluginSettings: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) => key,
  }),
}));

vi.mock("@/stores/settings-dirty-store", () => ({
  useSettingsDirty: vi.fn(),
}));

vi.mock("@/plugins/api", () => ({
  ApiError: class ApiError extends Error {},
  fetchPluginSettings: mocks.fetchPluginSettings,
  savePluginSettings: mocks.savePluginSettings,
}));

afterEach(cleanup);

beforeEach(() => {
  vi.clearAllMocks();
  mocks.fetchPluginSettings.mockResolvedValue({ bili_cookie: "" });
  mocks.savePluginSettings.mockResolvedValue({ bili_cookie: "" });
});

describe("插件设置段 · B 站评论 Cookie", () => {
  it("读出已保存的 Cookie 并回填", async () => {
    mocks.fetchPluginSettings.mockResolvedValue({
      bili_cookie: "SESSDATA=abc; bili_jct=def",
    });
    render(<BiliCommentsSettingsSection />);

    const input = (await screen.findByPlaceholderText(
      "SESSDATA=...; bili_jct=...",
    )) as HTMLTextAreaElement;
    await waitFor(() => expect(input.value).toBe("SESSDATA=abc; bili_jct=def"));
    expect(mocks.fetchPluginSettings).toHaveBeenCalledWith("bilicomments");
    const saveButton = screen.getByText("actions.save") as HTMLButtonElement;
    expect(saveButton.disabled).toBe(true);
  });

  it("修改后保存：写 plugin.bilicomments.bili_cookie 并提示已保存", async () => {
    render(<BiliCommentsSettingsSection />);
    const input = (await screen.findByPlaceholderText(
      "SESSDATA=...; bili_jct=...",
    )) as HTMLTextAreaElement;

    fireEvent.change(input, { target: { value: "  SESSDATA=xyz  " } });
    fireEvent.click(screen.getByText("actions.save"));

    await waitFor(() =>
      expect(mocks.savePluginSettings).toHaveBeenCalledWith("bilicomments", {
        bili_cookie: "SESSDATA=xyz",
      }),
    );
    expect(await screen.findByText("plugins.bili_comments.saved")).toBeTruthy();
  });
});
