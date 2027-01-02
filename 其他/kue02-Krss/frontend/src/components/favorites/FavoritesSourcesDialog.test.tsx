import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type {
  FavoritePublicAccount,
  FavoriteSourceStatus,
  FavoriteSyncResult,
  SiteCookieAccount,
} from "@/types/favorites";
import type { PluginLoginAction } from "@/plugins/types";

const mockState = vi.hoisted(() => ({
  statusSources: [] as FavoriteSourceStatus[],
  accounts: [] as SiteCookieAccount[],
  publicAccounts: [] as FavoritePublicAccount[],
  syncAccount: vi.fn(),
  addPublic: vi.fn(),
  deletePublic: vi.fn(),
  deleteAccount: vi.fn(),
  saveCredential: vi.fn(),
  showToast: vi.fn(),
  loginActions: [] as PluginLoginAction[],
  invokePluginAction: vi.fn(),
  fetchLoginActions: vi.fn(),
  getSiteCredential: vi.fn(),
  invalidateQueries: vi.fn(),
  clipboardWrite: vi.fn(),
  fields: undefined as Record<string, string> | undefined,
  legacyCookie: "",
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
  useSaveSiteCredential: () => ({
    mutateAsync: mockState.saveCredential,
    isPending: false,
  }),
  useSiteCredential: () => ({
    data: {
      site: "bilibili",
      cookie: mockState.legacyCookie,
      fields: mockState.fields,
      configured: true,
      accounts: mockState.accounts,
    },
    isLoading: false,
  }),
}));

vi.mock("@/plugins/api", () => ({
  fetchPluginLoginActions: mockState.fetchLoginActions,
  invokePluginAction: mockState.invokePluginAction,
}));

vi.mock("@/plugins/useLoginActions", () => ({
  usePluginLoginActions: () => mockState.loginActions,
}));

vi.mock("@/plugins/QrLoginModal", () => ({
  QrLoginModal: (props: {
    pluginId: string;
    image: string;
    onClose: () => void;
    onSuccess: () => void;
    onRetry: () => void;
  }) => (
    <div data-testid="qr-login-modal" data-plugin-id={props.pluginId} data-image={props.image}>
      <button type="button" data-testid="qr-success" onClick={props.onSuccess}>
        success
      </button>
      <button type="button" data-testid="qr-retry" onClick={props.onRetry}>
        retry
      </button>
      <button type="button" data-testid="qr-close" onClick={props.onClose}>
        close
      </button>
    </div>
  ),
}));

vi.mock("@tanstack/react-query", () => ({
  useQueryClient: () => ({ invalidateQueries: mockState.invalidateQueries }),
}));


vi.mock("@/api", () => ({
  getSiteCredential: mockState.getSiteCredential,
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
  mockState.deletePublic.mockReset();
  mockState.deleteAccount.mockReset();
  mockState.saveCredential.mockReset();
  mockState.showToast.mockReset();
  mockState.invokePluginAction.mockReset();
  mockState.fetchLoginActions.mockReset();
  mockState.getSiteCredential.mockReset();
  mockState.invalidateQueries.mockReset();
  mockState.clipboardWrite.mockReset();
  mockState.loginActions = [];
  mockState.fields = undefined;
  mockState.legacyCookie = "";
  Object.defineProperty(navigator, "clipboard", {
    configurable: true,
    value: { writeText: mockState.clipboardWrite },
  });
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

  it("添加公开来源成功后立刻自动刷新该账号（按来源挂载卡片，addPublic 带 source）", async () => {
    const added: FavoritePublicAccount = {
      id: "pub_new",
      source: "bilibili",
      input: "https://space.bilibili.com/123456",
      label: "B站 UID 123456",
      name: "新UP",
      routes: ["/bilibili/user/like/123456"],
      createdAt: "2026-12-25T00:00:00Z",
    };
    mockState.addPublic.mockResolvedValue(added);
    mockState.syncAccount.mockResolvedValue(okResult({ source: "bilibili", added: 5, total: 5 }));

    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);
    fireEvent.change(
      screen.getByLabelText("favorites.public_input_label"),
      { target: { value: "https://space.bilibili.com/123456" } },
    );
    fireEvent.click(screen.getByText("favorites.public_add"));

    await waitFor(() =>
      expect(mockState.addPublic).toHaveBeenCalledWith({
        source: "bilibili",
        input: "https://space.bilibili.com/123456",
      }),
    );
    await waitFor(() =>
      expect(mockState.syncAccount).toHaveBeenCalledWith({
        source: "bilibili",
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
describe("插件扫码登录动作（S1 通用登录动作）", () => {
  const qrStart = () => ({
    kind: "qr",
    payload: { image: "data:image/png;base64,AAAA", poll: { actionId: "login.poll" } },
  });

  it("没有可用登录动作时不显示扫码按钮，Cookie 粘贴回退保留", () => {
    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);
    expect(screen.queryByTestId("qr-login-bilibili")).toBeNull();
    expect(screen.getByText("favorites.save_cookie")).toBeTruthy();
  });

  it("匹配到动作：点击拉起扫码弹窗，成功后刷新站点凭证与状态", async () => {
    mockState.loginActions = [
      {
        pluginId: "site-login",
        pluginName: "站点登录",
        action: "login.start",
        label: "扫码登录",
        site: "bilibili",
        pollAction: "login.poll",
      },
    ];
    mockState.invokePluginAction.mockResolvedValue(qrStart());
    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    fireEvent.click(screen.getByTestId("qr-login-bilibili"));
    await waitFor(() =>
      expect(mockState.invokePluginAction).toHaveBeenCalledWith("site-login", "login.start", {
        surface: "settings.section",
        selection: {},
        params: {},
      }),
    );
    const modal = await screen.findByTestId("qr-login-modal");
    expect(modal.getAttribute("data-plugin-id")).toBe("site-login");
    expect(modal.getAttribute("data-image")).toBe("data:image/png;base64,AAAA");

    fireEvent.click(screen.getByTestId("qr-success"));
    await waitFor(() =>
      expect(mockState.invalidateQueries).toHaveBeenCalledWith({
        queryKey: ["site-credentials", "bilibili"],
      }),
    );
    expect(mockState.invalidateQueries).toHaveBeenCalledWith({
      queryKey: ["favorites", "status"],
    });
    expect(mockState.invalidateQueries).toHaveBeenCalledWith({
      queryKey: ["pluginSettings"],
    });
    expect(mockState.showToast).toHaveBeenCalledWith("favorites.login_success");
  });

  it("重试：过期后点刷新会重新拉起首动作", async () => {
    mockState.loginActions = [
      { pluginId: "site-login", pluginName: "站点登录", action: "login.start", site: "bilibili" },
    ];
    mockState.invokePluginAction.mockResolvedValue(qrStart());
    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    fireEvent.click(await screen.findByTestId("qr-login-bilibili"));
    await screen.findByTestId("qr-login-modal");

    fireEvent.click(screen.getByTestId("qr-retry"));
    await waitFor(() => expect(mockState.invokePluginAction).toHaveBeenCalledTimes(2));
    expect(mockState.invokePluginAction).toHaveBeenLastCalledWith("site-login", "login.start", {
      surface: "settings.section",
      selection: {},
      params: {},
    });
  });

  it("首动作抛错：toast 报错，不弹窗", async () => {
    mockState.loginActions = [
      { pluginId: "site-login", pluginName: "站点登录", action: "login.start", site: "bilibili" },
    ];
    mockState.invokePluginAction.mockRejectedValue(new Error("permission denied"));
    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    fireEvent.click(screen.getByTestId("qr-login-bilibili"));
    await waitFor(() => expect(mockState.showToast).toHaveBeenCalledWith("permission denied"));
    expect(screen.queryByTestId("qr-login-modal")).toBeNull();
  });

  it("首动作返回非 qr 结果：toast 报错，不弹窗", async () => {
    mockState.loginActions = [
      { pluginId: "site-login", pluginName: "站点登录", action: "login.start", site: "bilibili" },
    ];
    mockState.invokePluginAction.mockResolvedValue({ kind: "toast", payload: { message: "hi" } });
    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    fireEvent.click(screen.getByTestId("qr-login-bilibili"));
    await waitFor(() => expect(screen.queryByTestId("qr-login-modal")).toBeNull());
    expect(mockState.showToast).toHaveBeenCalledWith("plugins.schema_action_failed");
  });

  it("动作站点不匹配来源时不显示按钮（宿主零站点硬编码）", () => {
    mockState.loginActions = [
      { pluginId: "site-login", pluginName: "站点登录", action: "login.start", site: "zhihu" },
    ];
    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);
    expect(screen.queryByTestId("qr-login-bilibili")).toBeNull();
  });

  it("取消/关闭弹窗：停止轮询且不落凭证，弹窗关闭后可再次拉起", async () => {
    mockState.loginActions = [
      { pluginId: "site-login", pluginName: "站点登录", action: "login.start", site: "bilibili" },
    ];
    mockState.invokePluginAction.mockResolvedValue(qrStart());
    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    fireEvent.click(await screen.findByTestId("qr-login-bilibili"));
    await screen.findByTestId("qr-login-modal");

    fireEvent.click(screen.getByTestId("qr-close"));
    await waitFor(() => expect(screen.queryByTestId("qr-login-modal")).toBeNull());
    expect(mockState.showToast).not.toHaveBeenCalledWith("favorites.login_success");

    // 关闭后可再次拉起首动作
    fireEvent.click(screen.getByTestId("qr-login-bilibili"));
    await waitFor(() => expect(mockState.invokePluginAction).toHaveBeenCalledTimes(2));
  });

  const threeUnconfiguredSources = (): FavoriteSourceStatus[] => [
    { source: "bilibili", name: "B站", configured: false, count: 3, supportsPublic: true, cookieCount: 0, publicCount: 0 },
    { source: "zhihu", name: "知乎", configured: false, count: 1, supportsPublic: true, cookieCount: 0, publicCount: 0 },
    { source: "x", name: "X", configured: false, count: 0, supportsPublic: false, cookieCount: 0, publicCount: 0 },
  ];

  it("B站/知乎/X 三张卡片在无登录动作时都正常渲染，不出现扫码按钮，Cookie 保存路径不受影响", async () => {
    mockState.statusSources = threeUnconfiguredSources();
    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    expect(screen.getByTestId("favorite-source-bilibili")).toBeTruthy();
    expect(screen.getByTestId("favorite-source-zhihu")).toBeTruthy();
    expect(screen.getByTestId("favorite-source-x")).toBeTruthy();
    expect(screen.queryByTestId("qr-login-bilibili")).toBeNull();
    expect(screen.queryByTestId("qr-login-zhihu")).toBeNull();
    expect(screen.queryByTestId("qr-login-x")).toBeNull();

    // Cookie 输入框与保存按钮仍在；粘贴后走统一站点凭证保存，不报错。
    const biliCard = screen.getByTestId("favorite-source-bilibili");
    fireEvent.change(within(biliCard).getByLabelText("favorites.cookie_input_label"), {
      target: { value: "SESSDATA=abc123" },
    });
    fireEvent.click(within(biliCard).getByText("favorites.save_cookie"));
    expect(mockState.showToast).not.toHaveBeenCalledWith("favorites.cookie_save_failed");
    await waitFor(() =>
      expect(mockState.saveCredential).toHaveBeenCalledWith({
        site: "bilibili",
        cookie: "SESSDATA=abc123",
      }),
    );
  });

  it("动作按站点挂载：B站/知乎出现扫码按钮，X 不出现", () => {
    mockState.statusSources = threeUnconfiguredSources();
    mockState.loginActions = [
      { pluginId: "bilicomments", pluginName: "B站评论", action: "login.start", label: "扫码登录", site: "bilibili", pollAction: "login.poll" },
      { pluginId: "zhihucomments", pluginName: "知乎评论", action: "login.start", label: "扫码登录", site: "zhihu", pollAction: "login.poll" },
    ];
    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    expect(screen.getByTestId("qr-login-bilibili")).toBeTruthy();
    expect(screen.getByTestId("qr-login-zhihu")).toBeTruthy();
    expect(screen.queryByTestId("qr-login-x")).toBeNull();
  });
});

describe("站点凭证 fields 字段表消费", () => {
  beforeEach(() => {
    mockState.accounts = [];
  });

  it("复制优先读 fields.cookie，不回退旧顶层 cookie", async () => {
    mockState.fields = { cookie: "FIELD_COOKIE", extra: "keep-me" };
    mockState.legacyCookie = "LEGACY_COOKIE";
    mockState.getSiteCredential.mockResolvedValue({
      site: "bilibili",
      cookie: "LEGACY_COOKIE",
      fields: { cookie: "FIELD_COOKIE", extra: "keep-me" },
      configured: true,
      accounts: [],
    });

    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);
    fireEvent.click(screen.getByLabelText("actions.copy"));

    await waitFor(() =>
      expect(mockState.clipboardWrite).toHaveBeenCalledWith("FIELD_COOKIE"),
    );
    expect(mockState.clipboardWrite).not.toHaveBeenCalledWith("LEGACY_COOKIE");
  });

  it("响应没有 fields 时回退旧顶层 cookie", async () => {
    mockState.legacyCookie = "LEGACY_COOKIE";
    mockState.getSiteCredential.mockResolvedValue({
      site: "bilibili",
      cookie: "LEGACY_COOKIE",
      configured: true,
      accounts: [],
    });

    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);
    fireEvent.click(screen.getByLabelText("actions.copy"));

    await waitFor(() =>
      expect(mockState.clipboardWrite).toHaveBeenCalledWith("LEGACY_COOKIE"),
    );
  });

  it("保存 Cookie 只提交 cookie 字段，不回传其它字段（后端保留其余字段）", async () => {
    mockState.saveCredential.mockResolvedValue({
      site: "bilibili",
      cookie: "NEW_COOKIE",
      fields: { cookie: "NEW_COOKIE", extra: "keep-me" },
      configured: true,
      accounts: [],
    });

    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);
    fireEvent.change(screen.getByLabelText("favorites.cookie_input_label"), {
      target: { value: "NEW_COOKIE" },
    });
    fireEvent.click(screen.getByText("favorites.save_cookie"));

    await waitFor(() =>
      expect(mockState.saveCredential).toHaveBeenCalledWith({
        site: "bilibili",
        cookie: "NEW_COOKIE",
      }),
    );
  });
});

describe("插件来源卡片（credentialSite / loginSite / supportsPublic）", () => {
  const pluginStatus: FavoriteSourceStatus = {
    source: "githubstars.stars",
    pluginId: "githubstars",
    sourceId: "stars",
    name: "GitHub 星标",
    configured: true,
    count: 7,
    supportsPublic: true,
    cookieCount: 1,
    publicCount: 1,
    credentialSite: "github.com",
    loginSite: "github.com",
    lastSyncAt: new Date().toISOString(),
  };

  it("声明 credentialSite 的插件来源复用凭证账号区块，登录动作按 loginSite 匹配，公开主页按来源过滤", () => {
    mockState.statusSources = [pluginStatus];
    mockState.loginActions = [
      { pluginId: "githubstars", pluginName: "GitHub 星标", action: "login.start", site: "github.com" },
    ];
    mockState.publicAccounts = [
      {
        id: "pub_g",
        source: "githubstars.stars",
        input: "https://github.com/kue02",
        label: "kue02",
        name: "kue",
        routes: ["/github/user/stars/kue02"],
        createdAt: "2026-12-25T00:00:00Z",
      },
      {
        id: "pub_other",
        source: "bilibili",
        input: "https://space.bilibili.com/1",
        label: "B站 1",
        routes: ["/bilibili/user/like/1"],
        createdAt: "2026-12-25T00:00:00Z",
      },
    ];

    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    const card = screen.getByTestId("favorite-source-githubstars.stars");
    // 凭证账号区块复用（mock 的站点凭证账号在该卡片内可见）
    expect(within(card).getByTestId("cookie-account-ck_a1")).toBeTruthy();
    // 扫码按钮按 loginSite=github.com 匹配到动作
    expect(screen.getByTestId("qr-login-githubstars.stars")).toBeTruthy();
    // 公开主页只渲染本来源账号，其它来源不出现
    expect(within(card).getByTestId("public-account-pub_g")).toBeTruthy();
    expect(within(card).queryByTestId("public-account-pub_other")).toBeNull();
  });

  it("未声明 credentialSite 的插件来源走简化卡片：不渲染凭证账号与 Cookie 输入", () => {
    mockState.statusSources = [
      {
        source: "reddit.favorites",
        pluginId: "reddit",
        sourceId: "favorites",
        name: "Reddit 收藏",
        configured: false,
        count: 2,
        supportsPublic: false,
        cookieCount: 0,
        publicCount: 0,
      },
    ];
    mockState.loginActions = [];

    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    const card = screen.getByTestId("favorite-source-reddit.favorites");
    expect(within(card).queryByLabelText("favorites.cookie_input_label")).toBeNull();
    expect(within(card).queryByTestId("cookie-account-ck_a1")).toBeNull();
    expect(within(card).getByText("favorites.plugin_source_badge")).toBeTruthy();
  });
});

describe("通用凭证输入（credentialInputs：Token / API Key）", () => {
  const tokenStatus: FavoriteSourceStatus = {
    source: "githubstars.stars",
    pluginId: "githubstars",
    sourceId: "stars",
    name: "GitHub 星标",
    configured: true,
    count: 7,
    supportsPublic: false,
    cookieCount: 1,
    publicCount: 0,
    credentialSite: "github.com",
    credentialInputs: [
      {
        field: "token",
        label: "GitHub Personal Access Token（PAT）",
        placeholder: "ghp_... / github_pat_...",
        help: "仅读取公开仓库星标",
        secret: true,
        multiline: false,
      },
    ],
  };

  it("token PAT 声明渲染单行密码输入，界面无 Cookie 字样，保存按 fields 提交", async () => {
    mockState.statusSources = [tokenStatus];
    mockState.accounts = [
      { id: "tok_1", name: "kue", primary: true },
    ];

    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    const card = screen.getByTestId("favorite-source-githubstars.stars");
    const input = within(card).getByLabelText(
      "GitHub Personal Access Token（PAT）",
    ) as HTMLInputElement;
    expect(input.type).toBe("password");
    // 通用字段上下文不回退旧 Cookie 输入：无 Cookie 文本域、无旧 Cookie 输入框与保存按钮
    expect(within(card).queryByLabelText("favorites.cookie_input_label")).toBeNull();
    expect(within(card).queryByText("favorites.save_cookie")).toBeNull();
    expect(input.tagName).toBe("INPUT");
    expect(card.querySelector("textarea")).toBeNull();
    expect(card.textContent).toContain("favorites.credential_configured");

    fireEvent.change(input, { target: { value: "ghp_123" } });
    fireEvent.click(within(card).getByText("favorites.save_credential"));

    await waitFor(() =>
      expect(mockState.saveCredential).toHaveBeenCalledWith({
        site: "github.com",
        fields: { token: "ghp_123" },
      }),
    );
  });

  it("token 已保存账号（cookie 为空）不显示空尾与复制按钮，显示已保存文案，可删除", async () => {
    mockState.statusSources = [tokenStatus];
    mockState.accounts = [
      // 后端对无 cookie 的字段型账号会省略 cookie 字段，不能假设它一定是字符串
      { id: "tok_1", primary: true },
    ];

    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    const row = screen.getByTestId("cookie-account-tok_1");
    expect(row.textContent).toContain("favorites.credential_saved_label");
    // 无 cookie 可复制：不出现复制按钮
    expect(within(row).queryByLabelText("favorites.copy_account")).toBeNull();

    fireEvent.click(within(row).getByLabelText("favorites.delete_account"));
    await waitFor(() =>
      expect(mockState.deleteAccount).toHaveBeenCalledWith({
        site: "github.com",
        accountId: "tok_1",
      }),
    );
  });

  it("退出登录仍清空该站点凭证账号", async () => {
    mockState.statusSources = [tokenStatus];
    mockState.accounts = [
      { id: "tok_1", name: "kue", primary: true },
    ];

    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    const card = screen.getByTestId("favorite-source-githubstars.stars");
    fireEvent.click(within(card).getByText("favorites.logout_all"));
    await waitFor(() =>
      expect(mockState.saveCredential).toHaveBeenCalledWith({
        site: "github.com",
        cookie: "",
      }),
    );
  });

  it("未声明 credentialInputs 的旧来源仍渲染多行 Cookie 文本域", () => {
    mockState.statusSources = [
      {
        source: "bilibili",
        name: "B站",
        configured: false,
        count: 3,
        supportsPublic: true,
        cookieCount: 0,
        publicCount: 0,
      },
    ];
    mockState.accounts = [];

    render(<FavoritesSourcesDialog open onOpenChange={() => {}} />);

    const card = screen.getByTestId("favorite-source-bilibili");
    const legacyInput = within(card).getByLabelText("favorites.cookie_input_label");
    expect(legacyInput.tagName).toBe("TEXTAREA");
    expect(within(card).getByText("favorites.save_cookie")).toBeTruthy();
  });
});
