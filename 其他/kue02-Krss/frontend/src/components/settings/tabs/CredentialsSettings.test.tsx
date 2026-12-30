import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import type { ReactNode } from "react";
import { CredentialsSettings } from "./CredentialsSettings";

const mocks = vi.hoisted(() => ({
  getCredentialLibrary: vi.fn(),
  setCredentialAccountPrimary: vi.fn(),
  deleteCredentialAccount: vi.fn(),
  updateCredentialAccountFields: vi.fn(),
  showToast: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, vars?: Record<string, unknown>) => {
      if (key.startsWith("credentials.site_")) {
        return key.slice("credentials.site_".length);
      }
      return vars ? `${key}:${JSON.stringify(vars)}` : key;
    },
  }),
}));

vi.mock("@/api", () => ({
  getCredentialLibrary: mocks.getCredentialLibrary,
  setCredentialAccountPrimary: mocks.setCredentialAccountPrimary,
  deleteCredentialAccount: mocks.deleteCredentialAccount,
  updateCredentialAccountFields: mocks.updateCredentialAccountFields,
}));

vi.mock("@/stores/toast-store", () => ({
  showToast: mocks.showToast,
}));

// HeroUI v3 的 AlertDialog 只做普通容器（不跑 portal / 动画）
vi.mock("@heroui/react", () => {
  const Panel = ({ children }: { children?: ReactNode }) => <div>{children}</div>;
  const AlertDialog = Object.assign(Panel, {
    Backdrop: ({
      children,
      isOpen,
    }: {
      children?: ReactNode;
      isOpen?: boolean;
    }) => (isOpen === false ? null : <div role="alertdialog">{children}</div>),
    Container: Panel,
    Dialog: Panel,
    Header: Panel,
    Heading: Panel,
    Body: Panel,
    Footer: Panel,
  });
  const Avatar = Object.assign(
    ({ children }: { children?: ReactNode }) => <span>{children}</span>,
    {
      Image: ({ alt, src }: { alt?: string; src?: string }) =>
        src ? <img alt={alt ?? ""} src={src} /> : null,
      Fallback: Panel,
    },
  );
  return {
    AlertDialog,
    Avatar,
    Input: ({
      value,
      onChange,
      placeholder,
      type,
      autoComplete,
      "aria-label": ariaLabel,
    }: {
      value?: string;
      onChange?: (event: { target: { value: string } }) => void;
      placeholder?: string;
      type?: string;
      autoComplete?: string;
      "aria-label"?: string;
    }) => (
      <input
        value={value}
        onChange={(event) => onChange?.({ target: { value: event.target.value } })}
        placeholder={placeholder}
        type={type}
        autoComplete={autoComplete}
        aria-label={ariaLabel}
      />
    ),
    Button: ({
      children,
      onPress,
      isDisabled,
    }: {
      children?: ReactNode;
      onPress?: () => void;
      isDisabled?: boolean;
    }) => (
      <button type="button" disabled={isDisabled} onClick={onPress}>
        {children}
      </button>
    ),
  };
});

const LIBRARY = {
  sites: [
    {
      site: "bilibili",
      accounts: [
        { site: "bilibili", id: "a1", name: "林小满", label: "主号", primary: true },
        { site: "bilibili", id: "a2", name: "小号", primary: false },
      ],
    },
    { site: "zhihu", accounts: [] },
    { site: "x", accounts: [] },
  ],
};

beforeEach(() => {
  vi.clearAllMocks();
  mocks.getCredentialLibrary.mockResolvedValue(LIBRARY);
  mocks.setCredentialAccountPrimary.mockResolvedValue({ accounts: [] });
  mocks.deleteCredentialAccount.mockResolvedValue({ accounts: [] });
  mocks.updateCredentialAccountFields.mockResolvedValue({ sites: [], accounts: [] });
});

afterEach(cleanup);

describe("CredentialsSettings（设置 → 凭证库）", () => {
  it("按站点分区展示账号、默认徽标与空态；不显示任何凭证明文", async () => {
    const { container } = render(<CredentialsSettings />);
    expect(await screen.findByText("林小满")).toBeTruthy();
    expect(screen.getByText("小号")).toBeTruthy();
    expect(screen.getByText("credentials.default_badge")).toBeTruthy();
    expect(screen.getByText("zhihu")).toBeTruthy();
    expect(screen.getByText("x")).toBeTruthy();
    expect(screen.getAllByText("credentials.empty").length).toBeGreaterThanOrEqual(2);
    expect(container.textContent).toContain("credentials.page_title");
    expect(container.textContent).toContain("credentials.count");
    expect(mocks.getCredentialLibrary).toHaveBeenCalledTimes(1);
  });

  it("非默认账号可「设为默认」：调接口、toast 并刷新凭证库", async () => {
    render(<CredentialsSettings />);
    await screen.findByText("小号");
    fireEvent.click(screen.getByText("credentials.set_default"));
    await waitFor(() =>
      expect(mocks.setCredentialAccountPrimary).toHaveBeenCalledWith("bilibili", "a2"),
    );
    await waitFor(() =>
      expect(mocks.showToast).toHaveBeenCalledWith("credentials.set_default_success"),
    );
    expect(mocks.getCredentialLibrary).toHaveBeenCalledTimes(2);
  });

  it("删除账号需要确认：确认后调删除接口并刷新", async () => {
    render(<CredentialsSettings />);
    await screen.findByText("林小满");
    fireEvent.click(screen.getAllByText("credentials.delete")[0]!);
    const confirm = await screen.findByText("credentials.delete_confirm");
    expect(mocks.deleteCredentialAccount).not.toHaveBeenCalled();
    fireEvent.click(confirm);
    await waitFor(() =>
      expect(mocks.deleteCredentialAccount).toHaveBeenCalledWith("bilibili", "a1"),
    );
    await waitFor(() =>
      expect(mocks.showToast).toHaveBeenCalledWith("credentials.delete_success"),
    );
    expect(mocks.getCredentialLibrary).toHaveBeenCalledTimes(2);
  });

  it("账号字段 chip 展示掩码，可替换字段并刷新脱敏视图", async () => {
    mocks.getCredentialLibrary.mockResolvedValue({
      sites: [{
        site: "deepl.com",
        accounts: [{
          site: "deepl.com", id: "fa_1", label: "DeepL", primary: true,
          fields: { api_key: "••••••••" },
        }],
      }],
    });
    render(<CredentialsSettings />);
    expect(await screen.findByTestId("credential-field-api_key")).toBeTruthy();
    expect(screen.getByText("credentials.field_api_key")).toBeTruthy();
    expect(screen.getByText("••••••••")).toBeTruthy();

    fireEvent.click(screen.getByText("credentials.replace"));
    const input = await screen.findByPlaceholderText(/credentials.replace_placeholder/);
    fireEvent.change(input, { target: { value: "sk-new-key" } });
    fireEvent.click(screen.getByText("credentials.replace_save"));
    await waitFor(() =>
      expect(mocks.updateCredentialAccountFields).toHaveBeenCalledWith("deepl.com", "fa_1", { api_key: "sk-new-key" }),
    );
    await waitFor(() =>
      expect(mocks.showToast).toHaveBeenCalledWith("credentials.replace_success"),
    );
    expect(mocks.getCredentialLibrary).toHaveBeenCalledTimes(1);
  });

  it("读取失败显示错误与重试按钮", async () => {
    mocks.getCredentialLibrary.mockRejectedValueOnce(new Error("boom"));
    render(<CredentialsSettings />);
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toContain("boom");
    fireEvent.click(screen.getByText("credentials.retry"));
    await waitFor(() => expect(mocks.getCredentialLibrary).toHaveBeenCalledTimes(2));
    expect(await screen.findByText("林小满")).toBeTruthy();
  });
});