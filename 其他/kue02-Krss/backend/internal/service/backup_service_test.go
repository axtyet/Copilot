package service_test

import (
	"bytes"
	"context"
	"encoding/json"
	"strconv"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"

	"github.com/stretchr/testify/require"
)

func boolPtr(v bool) *bool { return &v }

// TestBackupService_RoundTrip 用一个含多层文件夹 + 多类型订阅（含 MCP）+ 覆盖项 + 设置的库，
// 导出后再导入到空库，断言层级 / 类型 / 归属 / 覆盖项 / 设置都还原。
func TestBackupService_RoundTrip(t *testing.T) {
	ctx := context.Background()

	// ---- 源库：造数据 ----
	srcDB := testutil.NewTestDB(t)
	srcFolders := repository.NewFolderRepository(srcDB)
	srcFeeds := repository.NewFeedRepository(srcDB)
	srcSettings := repository.NewSettingsRepository(srcDB)
	srcPlugins := repository.NewPluginRepository(srcDB)
	srcMCP := repository.NewMCPServerRepository(srcDB)

	parent, err := srcFolders.Create(ctx, "Tech", nil, "picture")
	require.NoError(t, err)
	child, err := srcFolders.Create(ctx, "Go", &parent.ID, "social")
	require.NoError(t, err)

	// 子文件夹里的普通订阅（social 类型 + 自动摘要 + 代理覆盖）
	socialFeed, err := srcFeeds.Create(ctx, model.Feed{
		FolderID:   &child.ID,
		Title:      "Go Weekly",
		URL:        "https://go.example.com/rss",
		Type:       "social",
		SourceType: model.FeedSourceRSS,
		SiteURL:    strPtr("https://go.example.com"),
	})
	require.NoError(t, err)
	socialFeed.AutoSummary = boolPtr(true)
	siteMode := model.ArticleModeSite
	socialFeed.ArticleMode = &siteMode
	socialFeed.ProxyMode = proxyModePtr(model.ProxyModeProxy)
	socialFeed.ProxyConfig = &model.ProxyOverrideConfig{Type: "http", Host: "127.0.0.1", Port: 8080, Username: "u", Password: "secret"}
	_, err = srcFeeds.Update(ctx, socialFeed)
	require.NoError(t, err)

	// 根级图片订阅（迁移 43 的 is_r18 列已不再由后端读写；这里仅作类型样例）
	_, err = srcFeeds.Create(ctx, model.Feed{Title: "Pics", URL: "https://pics.example.com/rss", Type: "picture", SourceType: model.FeedSourceRSS})
	require.NoError(t, err)

	// 父文件夹里的 MCP 订阅（带 mcp_config）
	mcpCfg := `{"url":"mcp://mcp.example.com/sse"}`
	_, err = srcFeeds.Create(ctx, model.Feed{
		FolderID:   &parent.ID,
		Title:      "MCP Feed",
		URL:        "mcp://mcp.example.com/sse",
		Type:       "article",
		SourceType: model.FeedSourceMCP,
		MCPConfig:  &mcpCfg,
	})
	require.NoError(t, err)

	// 设置（含一个凭证键，应被排除）
	require.NoError(t, srcSettings.Set(ctx, "ui.theme", "dark"))
	require.NoError(t, srcSettings.Set(ctx, "ai.api_key", "top-secret"))
	require.NoError(t, srcPlugins.Upsert(ctx, "com.example.plugin", true))
	_, err = srcMCP.Create(ctx, model.MCPServer{Name: "srv", URL: "mcp://mcp.example.com/sse", Transport: model.MCPTransportAuto})
	require.NoError(t, err)

	// ---- 导出 ----
	exporter := service.NewBackupService(srcFolders, srcFeeds, srcSettings, srcPlugins, srcMCP, repository.NewPluginDataRepository(srcDB))
	payload, err := exporter.Export(ctx)
	require.NoError(t, err)

	var doc service.BackupDocument
	require.NoError(t, json.Unmarshal(payload, &doc))
	require.Equal(t, "krss-backup", doc.Format)
	require.Equal(t, 2, len(doc.Folders))
	require.Equal(t, 3, len(doc.Feeds))
	require.Contains(t, doc.Settings, "ui.theme")
	require.NotContains(t, doc.Settings, "ai.api_key", "凭证键必须排除")
	require.Len(t, doc.Plugins, 1)
	require.Len(t, doc.MCPServers, 1)

	// 导出给订阅的代理配置打了码（密码清空）。
	var exportedSocial service.BackupFeed
	for _, f := range doc.Feeds {
		if f.URL == "https://go.example.com/rss" {
			exportedSocial = f
		}
	}
	require.NotNil(t, exportedSocial.ProxyConfig)
	require.Empty(t, exportedSocial.ProxyConfig.Password, "备份不落代理密码")
	require.NotNil(t, exportedSocial.ArticleMode)
	require.Equal(t, model.ArticleModeSite, *exportedSocial.ArticleMode, "导出保留正文打开方式三态")

	// ---- 导入到空库 ----
	dstDB := testutil.NewTestDB(t)
	dstFolders := repository.NewFolderRepository(dstDB)
	dstFeeds := repository.NewFeedRepository(dstDB)
	dstSettings := repository.NewSettingsRepository(dstDB)
	dstPlugins := repository.NewPluginRepository(dstDB)
	dstMCP := repository.NewMCPServerRepository(dstDB)

	importer := service.NewBackupService(dstFolders, dstFeeds, dstSettings, dstPlugins, dstMCP, repository.NewPluginDataRepository(dstDB))
	result, err := importer.Import(ctx, bytes.NewReader(payload))
	require.NoError(t, err)
	require.Equal(t, 2, result.FoldersCreated)
	require.Equal(t, 3, result.FeedsCreated)
	require.Equal(t, 0, result.FeedsSkipped)
	require.Equal(t, 1, result.MCPServersCreated)

	// 文件夹层级 + 类型还原
	dstFolderList, err := dstFolders.List(ctx)
	require.NoError(t, err)
	byName := map[string]model.Folder{}
	for _, f := range dstFolderList {
		byName[f.Name] = f
	}
	require.Equal(t, "picture", byName["Tech"].Type)
	require.Equal(t, "social", byName["Go"].Type)
	require.NotNil(t, byName["Go"].ParentID)
	require.Equal(t, byName["Tech"].ID, *byName["Go"].ParentID)

	// 订阅：类型 / 来源 / 归属 / 覆盖项 / MCP 配置还原
	dstFeedList, err := dstFeeds.List(ctx, nil)
	require.NoError(t, err)
	byURL := map[string]model.Feed{}
	for _, f := range dstFeedList {
		byURL[f.URL] = f
	}

	social := byURL["https://go.example.com/rss"]
	require.Equal(t, "social", social.Type)
	require.Equal(t, model.FeedSourceRSS, social.SourceType)
	require.NotNil(t, social.FolderID)
	require.Equal(t, byName["Go"].ID, *social.FolderID)
	require.NotNil(t, social.AutoSummary)
	require.True(t, *social.AutoSummary)
	require.NotNil(t, social.ArticleMode)
	require.Equal(t, model.ArticleModeSite, *social.ArticleMode, "导入还原正文打开方式三态")
	require.NotNil(t, social.ReaderMode)
	require.False(t, *social.ReaderMode)
	require.NotNil(t, social.ProxyMode)
	require.Equal(t, model.ProxyModeProxy, *social.ProxyMode)
	require.NotNil(t, social.ProxyConfig)
	require.Equal(t, "127.0.0.1", social.ProxyConfig.Host)
	require.Empty(t, social.ProxyConfig.Password, "密码不随备份还原")

	pics := byURL["https://pics.example.com/rss"]
	require.Equal(t, "picture", pics.Type)

	mcp := byURL["mcp://mcp.example.com/sse"]
	require.Equal(t, model.FeedSourceMCP, mcp.SourceType)
	require.NotNil(t, mcp.MCPConfig)
	require.Equal(t, `{"url":"mcp://mcp.example.com/sse"}`, *mcp.MCPConfig)
	require.NotNil(t, mcp.FolderID)
	require.Equal(t, byName["Tech"].ID, *mcp.FolderID)

	// 设置还原（凭证键不还原）
	theme, err := dstSettings.Get(ctx, "ui.theme")
	require.NoError(t, err)
	require.NotNil(t, theme)
	require.Equal(t, "dark", theme.Value)
	secret, err := dstSettings.Get(ctx, "ai.api_key")
	require.NoError(t, err)
	require.Nil(t, secret, "凭证键不应被导入")

	// 插件启停还原
	dstPluginsList, err := dstPlugins.List(ctx)
	require.NoError(t, err)
	require.Len(t, dstPluginsList, 1)
	require.Equal(t, "com.example.plugin", dstPluginsList[0].ID)
	require.True(t, dstPluginsList[0].Enabled)

	// MCP 连接还原（缺凭证默认禁用）
	dstMCPList, err := dstMCP.List(ctx)
	require.NoError(t, err)
	require.Len(t, dstMCPList, 1)
	require.Equal(t, "mcp://mcp.example.com/sse", dstMCPList[0].URL)
	require.False(t, dstMCPList[0].Enabled)

	// ---- 幂等：再导入一次全部跳过 ----
	result2, err := importer.Import(ctx, bytes.NewReader(payload))
	require.NoError(t, err)
	require.Equal(t, 0, result2.FoldersCreated)
	require.Equal(t, 0, result2.FeedsCreated)
	require.Equal(t, 3, result2.FeedsSkipped)
	require.Equal(t, 0, result2.MCPServersCreated)
}

func TestBackupService_Import_InvalidFormat(t *testing.T) {
	ctx := context.Background()
	db := testutil.NewTestDB(t)
	svc := service.NewBackupService(
		repository.NewFolderRepository(db),
		repository.NewFeedRepository(db),
		repository.NewSettingsRepository(db),
		repository.NewPluginRepository(db),
		repository.NewMCPServerRepository(db),
		repository.NewPluginDataRepository(db),
	)

	_, err := svc.Import(ctx, bytes.NewReader([]byte(`{"format":"not-krss","version":1}`)))
	require.ErrorIs(t, err, service.ErrInvalid)

	_, err = svc.Import(ctx, bytes.NewReader([]byte(`not json`)))
	require.ErrorIs(t, err, service.ErrInvalid)
}

// TestBackupService_Import_LegacyIsR18RestoredToPluginData 旧备份里的 isR18 标记要写回
// r18guard 插件的 feeds/marked 数据，不能因插件化而丢失。
func TestBackupService_Import_LegacyIsR18RestoredToPluginData(t *testing.T) {
	ctx := context.Background()
	db := testutil.NewTestDB(t)
	svc := service.NewBackupService(
		repository.NewFolderRepository(db),
		repository.NewFeedRepository(db),
		repository.NewSettingsRepository(db),
		repository.NewPluginRepository(db),
		repository.NewMCPServerRepository(db),
		repository.NewPluginDataRepository(db),
	)

	payload := `{"format":"krss-backup","version":1,"feeds":[{"url":"https://legacy.example.com/rss","title":"Legacy","type":"picture","sourceType":"rss","isR18":true}],"sections":["subscriptions"]}`
	result, err := svc.Import(ctx, bytes.NewReader([]byte(payload)))
	require.NoError(t, err)
	require.Equal(t, 1, result.FeedsCreated)

	feeds := repository.NewFeedRepository(db)
	list, err := feeds.List(ctx, nil)
	require.NoError(t, err)
	require.Len(t, list, 1)
	require.Equal(t, "https://legacy.example.com/rss", list[0].URL)

	pluginData := repository.NewPluginDataRepository(db)
	raw, err := pluginData.Get(ctx, "r18guard", "feeds", "marked", 0)
	require.NoError(t, err)
	require.JSONEq(t, `["`+strconv.FormatInt(list[0].ID, 10)+`"]`, raw)
}

// TestBackupService_Export_SensitiveAndNeverKeys 断言默认导出不含敏感凭证与永不出导键，
// 勾选凭证后才带出敏感键，但永不出导键（password_hash / jwt_secret）永不出现。
func TestBackupService_Export_SensitiveAndNeverKeys(t *testing.T) {
	ctx := context.Background()
	db := testutil.NewTestDB(t)
	folders := repository.NewFolderRepository(db)
	feeds := repository.NewFeedRepository(db)
	settings := repository.NewSettingsRepository(db)
	plugins := repository.NewPluginRepository(db)
	mcp := repository.NewMCPServerRepository(db)

	for _, kv := range [][2]string{
		{"ui.theme", "dark"},
		{"ai.api_key", "sk-secret"},
		{"general.rsshub_access_key", "rh-secret"},
		{"rsshub.access_key", "plugin-secret"},
		{"plugin.rsshub.access_key", "plugin-secret"},
		{"mcp.outbound_token", "mcp-secret"},
		{"mcp.outbound_token_prefix", "mcp-prefix"},
		{"notify.bark_url", "https://api.day.app/DEVICEKEY"},
		{"site.zhihu.credentials", `{"cookie":"zhihu-secret"}`},
		{"site.zhihu.cookie", "zhihu-legacy"},
		{"site.bilibili.cookies", `[{"cookie":"bili-secret"}]`},
		{"favorite.cookie_accounts", `[{"site":"zhihu","cookie":"fav-secret"}]`},
		{"plugin.zhihucomments.zhihu_cookie", "legacy-zhihu"},
		{"plugin.bilicomments.bili_cookie", "legacy-bili"},
		{"user.password_hash", "HASH"},
		{"user.jwt_secret", "JWTSECRET"},
	} {
		require.NoError(t, settings.Set(ctx, kv[0], kv[1]))
	}

	svc := service.NewBackupService(folders, feeds, settings, plugins, mcp, repository.NewPluginDataRepository(db))

	// ---- 默认导出（不含敏感凭证）----
	payload, err := svc.Export(ctx)
	require.NoError(t, err)
	var doc struct {
		Settings map[string]string `json:"settings"`
	}
	require.NoError(t, json.Unmarshal(payload, &doc))
	for _, k := range []string{
		"ai.api_key", "general.rsshub_access_key", "rsshub.access_key", "plugin.rsshub.access_key",
		"mcp.outbound_token", "mcp.outbound_token_prefix", "notify.bark_url",
		"site.zhihu.credentials", "site.zhihu.cookie", "site.bilibili.cookies",
		"favorite.cookie_accounts", "plugin.zhihucomments.zhihu_cookie", "plugin.bilicomments.bili_cookie",
		"user.password_hash", "user.jwt_secret",
	} {
		_, ok := doc.Settings[k]
		require.Falsef(t, ok, "默认导出不应包含敏感/永不出导键 %q", k)
	}
	require.Equal(t, "dark", doc.Settings["ui.theme"], "普通设置应正常导出")

	// ---- 显式勾选凭证 ----
	opts := service.DefaultBackupExportOptions()
	opts.Credentials = true
	payload2, err := svc.ExportWithOptions(ctx, opts)
	require.NoError(t, err)
	var doc2 struct {
		Settings map[string]string `json:"settings"`
	}
	require.NoError(t, json.Unmarshal(payload2, &doc2))
	require.Equal(t, "sk-secret", doc2.Settings["ai.api_key"])
	require.Equal(t, "rh-secret", doc2.Settings["general.rsshub_access_key"])
	require.Equal(t, "plugin-secret", doc2.Settings["rsshub.access_key"])
	require.Equal(t, "plugin-secret", doc2.Settings["plugin.rsshub.access_key"])
	require.Equal(t, "mcp-secret", doc2.Settings["mcp.outbound_token"])
	require.Equal(t, "https://api.day.app/DEVICEKEY", doc2.Settings["notify.bark_url"])
	require.Equal(t, `{"cookie":"zhihu-secret"}`, doc2.Settings["site.zhihu.credentials"], "勾选敏感凭证后站点凭证可导出")
	require.Equal(t, "zhihu-legacy", doc2.Settings["site.zhihu.cookie"])
	require.Equal(t, `[{"cookie":"bili-secret"}]`, doc2.Settings["site.bilibili.cookies"])
	require.Equal(t, `[{"site":"zhihu","cookie":"fav-secret"}]`, doc2.Settings["favorite.cookie_accounts"])
	require.Equal(t, "legacy-zhihu", doc2.Settings["plugin.zhihucomments.zhihu_cookie"])
	require.Equal(t, "legacy-bili", doc2.Settings["plugin.bilicomments.bili_cookie"])
	_, hasHash := doc2.Settings["user.password_hash"]
	_, hasJWT := doc2.Settings["user.jwt_secret"]
	require.False(t, hasHash, "永不出导键即使勾选凭证也不能导出")
	require.False(t, hasJWT, "永不出导键即使勾选凭证也不能导出")
}

// TestBackupService_R18Marked_RoundTrip 插件化后的新备份仍要带走 r18guard 标记：
// 导出用历史 isR18 字段承载，导入后写回 r18guard 的 plugin_data（ID 换成新库订阅 ID）。
func TestBackupService_R18Marked_RoundTrip(t *testing.T) {
	ctx := context.Background()
	srcDB := testutil.NewTestDB(t)
	srcFeeds := repository.NewFeedRepository(srcDB)
	srcPluginData := repository.NewPluginDataRepository(srcDB)
	srcFolders := repository.NewFolderRepository(srcDB)
	srcSettings := repository.NewSettingsRepository(srcDB)
	srcPlugins := repository.NewPluginRepository(srcDB)
	srcMCP := repository.NewMCPServerRepository(srcDB)

	marked, err := srcFeeds.Create(ctx, model.Feed{Title: "Marked", URL: "https://marked.example.com/rss", Type: "picture", SourceType: model.FeedSourceRSS})
	require.NoError(t, err)
	_, err = srcFeeds.Create(ctx, model.Feed{Title: "Normal", URL: "https://normal.example.com/rss", Type: "article", SourceType: model.FeedSourceRSS})
	require.NoError(t, err)
	require.NoError(t, srcPluginData.Put(ctx, "r18guard", "feeds", "marked", `["`+strconv.FormatInt(marked.ID, 10)+`"]`, 0))

	exporter := service.NewBackupService(srcFolders, srcFeeds, srcSettings, srcPlugins, srcMCP, srcPluginData)
	payload, err := exporter.Export(ctx)
	require.NoError(t, err)

	var doc service.BackupDocument
	require.NoError(t, json.Unmarshal(payload, &doc))
	require.Len(t, doc.Feeds, 2)
	for _, f := range doc.Feeds {
		if f.Title == "Marked" {
			require.NotNil(t, f.IsR18)
			require.True(t, *f.IsR18)
		} else {
			require.Nil(t, f.IsR18, "未标记的订阅不写 isR18")
		}
	}

	dstDB := testutil.NewTestDB(t)
	dstFeeds := repository.NewFeedRepository(dstDB)
	dstPluginData := repository.NewPluginDataRepository(dstDB)
	importer := service.NewBackupService(
		repository.NewFolderRepository(dstDB),
		dstFeeds,
		repository.NewSettingsRepository(dstDB),
		repository.NewPluginRepository(dstDB),
		repository.NewMCPServerRepository(dstDB),
		dstPluginData,
	)
	result, err := importer.Import(ctx, bytes.NewReader(payload))
	require.NoError(t, err)
	require.Equal(t, 2, result.FeedsCreated)

	list, err := dstFeeds.List(ctx, nil)
	require.NoError(t, err)
	var newMarkedID int64
	for _, f := range list {
		if f.URL == "https://marked.example.com/rss" {
			newMarkedID = f.ID
		}
	}
	require.NotZero(t, newMarkedID)
	raw, err := dstPluginData.Get(ctx, "r18guard", "feeds", "marked", 0)
	require.NoError(t, err)
	require.JSONEq(t, `["`+strconv.FormatInt(newMarkedID, 10)+`"]`, raw)
}

// TestBackupService_Import_LegacyIsR18MergesExistingMarks 旧备份导入已存在的订阅时也补齐标记，
// 并与插件已有的标记合并、去重。
func TestBackupService_Import_LegacyIsR18MergesExistingMarks(t *testing.T) {
	ctx := context.Background()
	db := testutil.NewTestDB(t)
	feeds := repository.NewFeedRepository(db)
	pluginData := repository.NewPluginDataRepository(db)
	existing, err := feeds.Create(ctx, model.Feed{Title: "Legacy", URL: "https://legacy.example.com/rss", Type: "picture", SourceType: model.FeedSourceRSS})
	require.NoError(t, err)
	require.NoError(t, pluginData.Put(ctx, "r18guard", "feeds", "marked", `["999"]`, 0))

	svc := service.NewBackupService(
		repository.NewFolderRepository(db),
		feeds,
		repository.NewSettingsRepository(db),
		repository.NewPluginRepository(db),
		repository.NewMCPServerRepository(db),
		pluginData,
	)
	payload := `{"format":"krss-backup","version":1,"feeds":[{"url":"https://legacy.example.com/rss","title":"Legacy","type":"picture","sourceType":"rss","isR18":true}],"sections":["subscriptions"]}`
	for i := 0; i < 2; i++ {
		result, err := svc.Import(ctx, bytes.NewReader([]byte(payload)))
		require.NoError(t, err)
		require.Equal(t, 1, result.FeedsSkipped)
	}
	raw, err := pluginData.Get(ctx, "r18guard", "feeds", "marked", 0)
	require.NoError(t, err)
	require.JSONEq(t, `["999","`+strconv.FormatInt(existing.ID, 10)+`"]`, raw)
}
