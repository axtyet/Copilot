import { beforeEach, describe, expect, it, vi } from "vitest";

import { getAuthToken, setAuthToken } from "@/api";
import { useAuthStore } from "./auth-store";

describe("auth-store", () => {
  const storage = (() => {
    const data = new Map<string, string>();
    return {
      getItem: (key: string) => data.get(key) ?? null,
      setItem: (key: string, value: string) => {
        data.set(key, value);
      },
      removeItem: (key: string) => {
        data.delete(key);
      },
      clear: () => {
        data.clear();
      },
    };
  })();

  beforeEach(() => {
    vi.restoreAllMocks();
    vi.stubGlobal("localStorage", storage);
    localStorage.clear();
    useAuthStore.setState({
      state: "loading",
      user: null,
      error: null,
      shouldRedirectToRoot: false,
    });
  });

  it("401 初始化失败时只清本地会话，不调用 logout 接口", async () => {
    setAuthToken("expired-token");

    const fetchMock = vi
      .spyOn(globalThis, "fetch")
      .mockResolvedValueOnce(
        new Response(JSON.stringify({ exists: true }), {
          status: 200,
          headers: { "Content-Type": "application/json" },
        }),
      )
      .mockResolvedValueOnce(
        new Response(JSON.stringify({ error: "invalid token" }), {
          status: 401,
          headers: { "Content-Type": "application/json" },
        }),
      );

    await useAuthStore.getState().initialize();

    expect(fetchMock).toHaveBeenCalledTimes(2);
    expect(fetchMock.mock.calls[0]?.[0]).toBe("/api/auth/status");
    expect(fetchMock.mock.calls[1]?.[0]).toBe("/api/auth/me");
    expect(getAuthToken()).toBeNull();
    expect(useAuthStore.getState().state).toBe("unauthenticated");
    expect(useAuthStore.getState().user).toBeNull();
    expect(useAuthStore.getState().shouldRedirectToRoot).toBe(true);
  });

  it("handleUnauthorized 会直接清理本地 token 并触发回根路径", () => {
    setAuthToken("expired-token");
    useAuthStore.setState({
      state: "authenticated",
      user: {
        username: "alice",
        nickname: "Alice",
        email: "alice@example.com",
        avatarUrl: "",
      },
      error: "stale error",
    });

    useAuthStore.getState().handleUnauthorized();

    expect(getAuthToken()).toBeNull();
    expect(useAuthStore.getState().state).toBe("unauthenticated");
    expect(useAuthStore.getState().user).toBeNull();
    expect(useAuthStore.getState().error).toBeNull();
    expect(useAuthStore.getState().shouldRedirectToRoot).toBe(true);
  });

  it("断网且有 token 与本地用户缓存时回落为已登录（离线可读首屏）", async () => {
    setAuthToken("valid-token");
    localStorage.setItem(
      "krss-auth-user",
      JSON.stringify({
        username: "dev",
        nickname: "Dev",
        email: "dev@example.com",
        avatarUrl: "",
      }),
    );
    vi.spyOn(globalThis, "fetch").mockRejectedValue(new TypeError("Failed to fetch"));

    await useAuthStore.getState().initialize();

    expect(getAuthToken()).toBe("valid-token");
    expect(useAuthStore.getState().state).toBe("authenticated");
    expect(useAuthStore.getState().user?.username).toBe("dev");
  });

  it("断网但没有本地用户缓存时仍显示网络错误页", async () => {
    setAuthToken("valid-token");
    vi.spyOn(globalThis, "fetch").mockRejectedValue(new TypeError("Failed to fetch"));

    await useAuthStore.getState().initialize();

    expect(useAuthStore.getState().state).toBe("network-error");
    expect(useAuthStore.getState().user).toBeNull();
  });

  it("初始化成功后缓存用户信息，登出时清掉", async () => {
    setAuthToken("valid-token");
    vi.spyOn(globalThis, "fetch")
      .mockResolvedValueOnce(
        new Response(JSON.stringify({ exists: true }), {
          status: 200,
          headers: { "Content-Type": "application/json" },
        }),
      )
      .mockResolvedValueOnce(
        new Response(
          JSON.stringify({
            username: "dev",
            nickname: "Dev",
            email: "dev@example.com",
            avatarUrl: "",
          }),
          { status: 200, headers: { "Content-Type": "application/json" } },
        ),
      );

    await useAuthStore.getState().initialize();

    expect(useAuthStore.getState().state).toBe("authenticated");
    expect(localStorage.getItem("krss-auth-user")).toContain("dev");

    useAuthStore.getState().handleUnauthorized();
    expect(localStorage.getItem("krss-auth-user")).toBeNull();
  });

  it("consumeRootRedirect 会清除一次性跳转标记", () => {
    useAuthStore.setState({ shouldRedirectToRoot: true });

    useAuthStore.getState().consumeRootRedirect();

    expect(useAuthStore.getState().shouldRedirectToRoot).toBe(false);
  });
});
