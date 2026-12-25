import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type {
  FavoritePublicAccount,
  FavoriteSourceStatus,
  FavoriteSyncResult,
  SiteCookieAccount,
} from "@/types/favorites";

const mockState = vi.hoisted(() => ({
  statusSources: [] as FavoriteSourceStatus[],
  accounts: [] as SiteCookieAccount[],
  publicAccounts: [] as FavoritePublicAccount[],
  syncAccount: vi.fn(),
  addPublic: vi.fn(),
  deletePublic: vi.fn(),
  deleteAccount: vi.fn(),
  showToast: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) => key,
    i18n: { language: "zh" },
  }),
}));

vi.mock("@/hooks/useFavorites", () => ({
  useFavoriteStatus: () => ({
    data: { sources: mockState.statusSources },
    isLoading: false,
  }),
  useSyncFavorites: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useSyncFavoriteAccount: () => ({ mutateAsync: mockState.syncAccount }),
  useFavoritePublicAccounts: () => ({
    data: { accounts: mockState.publicAccounts },
  }),
  useAddFavoritePublicAccount: () => ({
    mutateAsync: mockState.addPublic,
    isPending: false,
  }),
  useDeleteFavoritePublicAccount: () => ({
    mutateAsync: mockState.deletePublic,
    isPending: false,
  }),
  useDeleteSiteCredentialAccount: () => ({
    mutateAsync: mockState.deleteAccount,
    isPending: false,
  }),
  useSaveSiteCredential: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useSiteCredential: () => ({
    data: { site: "bilibili", cookie: "", configured: true, accounts: mockState.accounts },
    isLoading: false,
  }),
}));

vi.mock("@/plugins/api", () => ({
  createBilibiliLoginQRCode: vi.fn(),
  createZhihuLoginQRCode: vi.fn(),
  pollBilibiliLoginStatus: vi.fn(),
  pollZhihuLoginStatus: vi.fn(),
  resumeZhihuLoginQRCode: vi.fn(),
}));

vi.mock("@/components/zhihu/ZhihuVerifyPanel", () => ({
  ZhihuVerifyPanel: () => null,
}));

vi.mock("@/api", () => ({
  getSiteCredential: vi.fn(),
}));

vi.mock("@/stores/toast-store", () => ({
  showToast: mockState.showToast,
}));

import { FavoritesSourcesDialog } from "./FavoritesSourcesDialog";

function okResult(overrides: Partial<FavoriteSyncResult> = {}): FavoriteSyncResult {
  return {
    source: "bilibili",
    added: 2,
    updated: 0,
    removed: 0,
    total: 2,
    truncated: false,
    ...overrides,
  };
}

beforeEach(() => {
  mockState.statusSources = [
    {
      source: "bilibili",
      name: "B站",
      configured: true,
      count: 3,
      supportsQrLogin: true,
      supportsPublic: true,
      cookieCount: 2,
      publicCount: 2,
    },
  ];
  mockState.accounts = [
    {
      id: "ck_a1",
      name: "主号",
      label: "主号",
      cookie: "SESSDATA=aaa111",
      primary: true,
      avatar: "https://example.com/a.jpg",
    },
    {
      id: "ck_a2",
      name: "小号",
      label: "小号",
      cookie: "SESSDATA=bbb222",
      primary: false,
    },
  ];
  mockState.publicAccounts = [
    {
      id: "pub_1",
      source: "bilibili",
      input: "https://space.bilibili.com/12345",
      label: "B站 UID 12345",
      name: "测试UP",
      avatar: "https://example.com/up.jpg",
      routes: ["/bilibili/user/like/12345", "/bilibili/user/fav/12345"],
      createdAt: "2026-12-24T00:00:00Z",
    },
    {
      id: "pub_2",
      source: "bilibili",
      input: "https://space.bilibili.com/67890",
      label: "B站 UID 67890",
      routes: ["/bilibili/user/like/67890"],
      createdAt: "2026-12-24T00:00:00Z",
    },
  ];
  mockState.syncAccount.mockReset();
  mockState.addPublic.mockReset();
  mockState.showToast.mockReset();
});

afterEach(() => {
  cleanup();
});

describe("FavoritesSourcesDialog 账号独立刷新", () => {
  it("Cookie 账号行在删除按钮前有独立刷新按钮，只刷新该账号且 loading 互不影响", async () => {
    let resolveFirst: (value: FavoriteSyncResult) => void = () => {};
    const firstPending = new Promise<FavoriteSyncResult>((resolve) => {
      resolveFirst = resolve;
    });
    mockState.syncAccount.mockImplementation(({ accountId }: { accountId: string }) => {
      if (accountId === "ck_a1") return firstPending;
      return Promise.resolve(okResult());
    });

    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    const row = screen.getByTestId("cookie-account-ck_a1");
    const refreshBtn = within(row).getByTestId("refresh-cookie-account-ck_a1");
    const deleteBtn = within(row).getByLabelText("favorites.delete_account");
    // 刷新按钮紧挨在删除按钮前面
    expect(
      Boolean(refreshBtn.compareDocumentPosition(deleteBtn) & Node.DOCUMENT_POSITION_FOLLOWING),
    ).toBe(true);

    fireEvent.click(refreshBtn);
    await waitFor(() =>
      expect(mockState.syncAccount).toHaveBeenCalledWith({
        source: "bilibili",
        accountId: "ck_a1",
      }),
    );

    // 只有被点的那一行进入 loading，另一个账号按钮不受全局 pending 影响
    await waitFor(() =>
      expect(
        (screen.getByTestId("refresh-cookie-account-ck_a1") as HTMLButtonElement).disabled,
      ).toBe(true),
    );
    expect(
      (screen.getByTestId("refresh-cookie-account-ck_a2") as HTMLButtonElement).disabled,
    ).toBe(false);

    await act(async () => {
      resolveFirst(okResult());
    });
    await waitFor(() =>
      expect(mockState.showToast).toHaveBeenCalledWith("favorites.account_refreshed"),
    );
    expect(mockState.showToast).not.toHaveBeenCalledWith(
      "favorites.account_refresh_failed",
    );
  });

  it("刷新失败有明确 toast（抛错与 result.error 两种）", async () => {
    mockState.syncAccount.mockRejectedValueOnce(new Error("网络错误"));
    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);
    fireEvent.click(screen.getByTestId("refresh-cookie-account-ck_a1"));
    await waitFor(() =>
      expect(mockState.showToast).toHaveBeenCalledWith("favorites.account_refresh_failed"),
    );

    mockState.showToast.mockReset();
    mockState.syncAccount.mockResolvedValueOnce(okResult({ error: "B站登录已过期" }));
    fireEvent.click(screen.getByTestId("refresh-cookie-account-ck_a1"));
    await waitFor(() =>
      expect(mockState.showToast).toHaveBeenCalledWith("favorites.account_refresh_failed"),
    );
  });

  it("公开主页行优先展示真实姓名与头像，label 兜底，并支持单独刷新", async () => {
    mockState.syncAccount.mockResolvedValue(okResult());
    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    const withProfile = screen.getByTestId("public-account-pub_1");
    expect(withProfile.textContent).toContain("测试UP");
    expect(withProfile.textContent).not.toContain("B站 UID 12345");
    expect(withProfile.querySelector("img")?.getAttribute("src")).toBe(
      "https://example.com/up.jpg",
    );

    const fallback = screen.getByTestId("public-account-pub_2");
    expect(fallback.textContent).toContain("B站 UID 67890");
    expect(fallback.querySelector("img")).toBeNull();

    const refreshBtn = within(withProfile).getByTestId("refresh-public-account-pub_1");
    const deleteBtn = within(withProfile).getByLabelText("favorites.public_delete_aria");
    expect(
      Boolean(refreshBtn.compareDocumentPosition(deleteBtn) & Node.DOCUMENT_POSITION_FOLLOWING),
    ).toBe(true);

    fireEvent.click(refreshBtn);
    await waitFor(() =>
      expect(mockState.syncAccount).toHaveBeenCalledWith({
        source: "bilibili",
        accountId: "pub_1",
      }),
    );
    await waitFor(() =>
      expect(mockState.showToast).toHaveBeenCalledWith("favorites.account_refreshed"),
    );
    // 另一个公开账号的刷新按钮保持可用
    expect(
      (screen.getByTestId("refresh-public-account-pub_2") as HTMLButtonElement).disabled,
    ).toBe(false);
  });

  it("公开头像加载失败后，头像 URL 刷新为新的地址会重新显示", () => {
    const { rerender } = render(
      <FavoritesSourcesDialog open onOpenChange={() => {}} />,
    );
    const row = screen.getByTestId("public-account-pub_1");
    const broken = row.querySelector("img");
    expect(broken).not.toBeNull();
    fireEvent.error(broken!);
    expect(row.querySelector("img")).toBeNull();

    const [first, ...rest] = mockState.publicAccounts;
    mockState.publicAccounts = [
      {
        ...first!,
        avatar: "https://example.com/up-new.jpg",
      },
      ...rest,
    ];
    rerender(<FavoritesSourcesDialog open onOpenChange={() => {}} />);
    const recovered = screen
      .getByTestId("public-account-pub_1")
      .querySelector("img");
    expect(recovered?.getAttribute("src")).toBe(
      "https://example.com/up-new.jpg",
    );
  });

  it("添加公开来源成功后立刻自动刷新该账号", async () => {
    const added: FavoritePublicAccount = {
      id: "pub_new",
      source: "zhihu",
      input: "https://www.zhihu.com/people/someone",
      label: "知乎主页 someone",
      name: "知乎用户",
      routes: ["/zhihu/people/activities/someone"],
      createdAt: "2026-12-25T00:00:00Z",
    };
    mockState.addPublic.mockResolvedValue(added);
    mockState.syncAccount.mockResolvedValue(okResult({ source: "zhihu", added: 5, total: 5 }));

    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);
    fireEvent.change(
      screen.getByLabelText("favorites.public_input_label"),
      { target: { value: "https://www.zhihu.com/people/someone" } },
    );
    fireEvent.click(screen.getByText("favorites.public_add"));

    await waitFor(() =>
      expect(mockState.addPublic).toHaveBeenCalledWith({
        input: "https://www.zhihu.com/people/someone",
      }),
    );
    await waitFor(() =>
      expect(mockState.syncAccount).toHaveBeenCalledWith({
        source: "zhihu",
        accountId: "pub_new",
      }),
    );
    await waitFor(() =>
      expect(mockState.showToast).toHaveBeenCalledWith("favorites.public_added"),
    );
    await waitFor(() =>
      expect(mockState.showToast).toHaveBeenCalledWith("favorites.account_refreshed"),
    );
  });
});