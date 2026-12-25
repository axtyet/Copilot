/** VS Code 主题商店相关的后端接口类型。 */

/** `GET /api/theme/marketplace/search` 返回的单条搜索结果。 */
export interface ThemeMarketplaceItem {
  extensionId: string;
  displayName: string;
  publisher: string;
  description: string;
  installs: number;
}

export interface ThemeMarketplaceSearchResponse {
  themes: ThemeMarketplaceItem[];
}

/** `POST /api/theme/marketplace/import` 返回的单套主题。 */
export interface ImportedVscodeTheme {
  label: string;
  uiTheme: string;
  /** true 表示依赖 include 的 base 主题，本功能不支持导入。 */
  hasInclude: boolean;
  /** 主题 JSON 原文（可能是 JSONC）。 */
  contents: string;
}

export interface ThemeMarketplaceImportResponse {
  extensionId: string;
  themes: ImportedVscodeTheme[];
}
