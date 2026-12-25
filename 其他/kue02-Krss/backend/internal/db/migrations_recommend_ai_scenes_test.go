package db_test

import (
	"database/sql"
	"fmt"
	"testing"

	"krss/backend/internal/db"

	"github.com/stretchr/testify/require"
	_ "modernc.org/sqlite"
)

const recommendSceneMarker = "migration.recommend_ai_scene_defaults"

const recommendSceneProviders = `[
	{"id":"ts","name":"TS","provider":"typesafe","baseUrl":"https://api.typesafe.ai","model":"jev-latest","apiKey":"k"},
	{"id":"chat","name":"Chat","provider":"compatible","baseUrl":"https://chat.example.com/v1","model":"chat-model","apiKey":"k"}
]`

func openRecommendSceneDB(t *testing.T, name string) *sql.DB {
	t.Helper()
	dsn := fmt.Sprintf("file:%s?mode=memory&cache=shared&_pragma=foreign_keys(1)", name)
	database, err := sql.Open("sqlite", dsn)
	require.NoError(t, err)
	t.Cleanup(func() { _ = database.Close() })
	require.NoError(t, db.Migrate(database))
	return database
}

// seedRecommendSceneSettings 模拟升级前的老设置：删掉新键和 marker，再写入给定键值。
func seedRecommendSceneSettings(t *testing.T, database *sql.DB, values map[string]string) {
	t.Helper()
	_, err := database.Exec(`DELETE FROM settings WHERE key IN (?, ?, ?, ?, ?)`,
		recommendSceneMarker,
		"ai.scene_quality",
		"ai.scene_automation",
		"ai.scene_recommend_profile",
		"ai.scene_recommend_judge",
	)
	require.NoError(t, err)
	for k, v := range values {
		_, err = database.Exec(`INSERT INTO settings (key, value, updated_at) VALUES (?, ?, '2026-01-01T00:00:00Z')`, k, v)
		require.NoError(t, err)
	}
}

func recommendSettingValue(t *testing.T, database *sql.DB, key string) (string, bool) {
	t.Helper()
	var value string
	err := database.QueryRow(`SELECT value FROM settings WHERE key = ?`, key).Scan(&value)
	if err == sql.ErrNoRows {
		return "", false
	}
	require.NoError(t, err)
	return value, true
}

// 升级前：画像借「自动化」、阅读判定借「质量打分」（必须指向 typesafe 才真正判定）。
// 迁移把旧配置复制到两个新场景，老键原样保留。
func TestMigrate_RecommendAIScenes_CopiesOldDefaults(t *testing.T) {
	database := openRecommendSceneDB(t, "recommend_scene_copy")
	seedRecommendSceneSettings(t, database, map[string]string{
		"ai.providers":        recommendSceneProviders,
		"ai.scene_quality":    "provider:ts",
		"ai.scene_automation": "provider:chat#chat-model-2",
	})

	require.NoError(t, db.Migrate(database))

	profile, ok := recommendSettingValue(t, database, "ai.scene_recommend_profile")
	require.True(t, ok)
	require.Equal(t, "provider:chat#chat-model-2", profile)
	judge, ok := recommendSettingValue(t, database, "ai.scene_recommend_judge")
	require.True(t, ok)
	require.Equal(t, "provider:ts", judge)
	// 老键仍保留给质量打分 / 自动化场景。
	quality, _ := recommendSettingValue(t, database, "ai.scene_quality")
	automation, _ := recommendSettingValue(t, database, "ai.scene_automation")
	require.Equal(t, "provider:ts", quality)
	require.Equal(t, "provider:chat#chat-model-2", automation)
	_, marked := recommendSettingValue(t, database, recommendSceneMarker)
	require.True(t, marked)
}

// 质量打分配的是普通聊天模型（旧行为下阅读判定本来就不跑）：不复制到阅读判定；
// 自动化场景为空（= 跟随当前使用）：不生成画像场景键。
func TestMigrate_RecommendAIScenes_SkipsInactiveOldScenes(t *testing.T) {
	database := openRecommendSceneDB(t, "recommend_scene_skip")
	seedRecommendSceneSettings(t, database, map[string]string{
		"ai.providers":        recommendSceneProviders,
		"ai.scene_quality":    "provider:chat",
		"ai.scene_automation": "",
	})

	require.NoError(t, db.Migrate(database))

	_, hasProfile := recommendSettingValue(t, database, "ai.scene_recommend_profile")
	_, hasJudge := recommendSettingValue(t, database, "ai.scene_recommend_judge")
	require.False(t, hasProfile)
	require.False(t, hasJudge)
}

// 新键已经显式写过（哪怕写的是空串 = 不判定）就不能被旧值覆盖。
func TestMigrate_RecommendAIScenes_KeepsExplicitNewValues(t *testing.T) {
	database := openRecommendSceneDB(t, "recommend_scene_keep")
	seedRecommendSceneSettings(t, database, map[string]string{
		"ai.providers":               recommendSceneProviders,
		"ai.scene_quality":           "provider:ts",
		"ai.scene_automation":        "provider:chat",
		"ai.scene_recommend_profile": "provider:chat#explicit-model",
		"ai.scene_recommend_judge":   "",
	})

	require.NoError(t, db.Migrate(database))

	profile, _ := recommendSettingValue(t, database, "ai.scene_recommend_profile")
	require.Equal(t, "provider:chat#explicit-model", profile)
	judge, ok := recommendSettingValue(t, database, "ai.scene_recommend_judge")
	require.True(t, ok)
	require.Equal(t, "", judge, "显式空值（不判定）不可被旧 quality 值覆盖")
}

// 迁移只跑一次：marker 落下后，用户把新键改成别的值，再次 Migrate 不会再从旧键复制。
func TestMigrate_RecommendAIScenes_RunsOnce(t *testing.T) {
	database := openRecommendSceneDB(t, "recommend_scene_once")
	seedRecommendSceneSettings(t, database, map[string]string{
		"ai.providers":        recommendSceneProviders,
		"ai.scene_quality":    "provider:ts",
		"ai.scene_automation": "provider:chat",
	})
	require.NoError(t, db.Migrate(database))

	_, err := database.Exec(`UPDATE settings SET value = '' WHERE key = 'ai.scene_recommend_judge'`)
	require.NoError(t, err)
	require.NoError(t, db.Migrate(database))

	judge, _ := recommendSettingValue(t, database, "ai.scene_recommend_judge")
	require.Equal(t, "", judge)
}

// 带 #<model> 的旧质量打分 TypeSafe 值原样复制；旧自动化指向 TypeSafe 不复制到画像生成。
func TestMigrate_RecommendAIScenes_ModelSuffixAndTypeSafeAutomation(t *testing.T) {
	database := openRecommendSceneDB(t, "recommend_scene_model_suffix")
	seedRecommendSceneSettings(t, database, map[string]string{
		"ai.providers":        recommendSceneProviders,
		"ai.scene_quality":    "provider:ts#jev-1.14.0",
		"ai.scene_automation": "provider:ts",
	})

	require.NoError(t, db.Migrate(database))

	judge, ok := recommendSettingValue(t, database, "ai.scene_recommend_judge")
	require.True(t, ok)
	require.Equal(t, "provider:ts#jev-1.14.0", judge)
	_, hasProfile := recommendSettingValue(t, database, "ai.scene_recommend_profile")
	require.False(t, hasProfile, "自动化指向 TypeSafe（不支持 chat 补全）不应复制为画像生成场景")
}

// ai.providers 缺失或损坏：无法确认旧质量打分指向 TypeSafe，不复制到判定；自动化值照常复制。
func TestMigrate_RecommendAIScenes_ProvidersMissingOrBroken(t *testing.T) {
	for _, tc := range []struct {
		name      string
		providers *string
	}{
		{name: "missing", providers: nil},
		{name: "broken", providers: strPtr("{not-json")},
	} {
		t.Run(tc.name, func(t *testing.T) {
			database := openRecommendSceneDB(t, "recommend_scene_providers_"+tc.name)
			values := map[string]string{
				"ai.scene_quality":    "provider:ts",
				"ai.scene_automation": "provider:chat",
			}
			if tc.providers != nil {
				values["ai.providers"] = *tc.providers
			}
			seedRecommendSceneSettings(t, database, values)

			require.NoError(t, db.Migrate(database))

			_, hasJudge := recommendSettingValue(t, database, "ai.scene_recommend_judge")
			require.False(t, hasJudge)
			profile, hasProfile := recommendSettingValue(t, database, "ai.scene_recommend_profile")
			require.True(t, hasProfile)
			require.Equal(t, "provider:chat", profile)
		})
	}
}

// marker 已写入后即使再次跑迁移，也不会从旧键补写任何新键。
func TestMigrate_RecommendAIScenes_MarkerPreventsBackfill(t *testing.T) {
	database := openRecommendSceneDB(t, "recommend_scene_marker")
	seedRecommendSceneSettings(t, database, map[string]string{
		"ai.providers":        recommendSceneProviders,
		"ai.scene_quality":    "provider:ts",
		"ai.scene_automation": "provider:chat",
	})
	_, err := database.Exec(`INSERT INTO settings (key, value, updated_at) VALUES (?, '1', '2026-01-01T00:00:00Z')`, recommendSceneMarker)
	require.NoError(t, err)

	require.NoError(t, db.Migrate(database))

	_, hasJudge := recommendSettingValue(t, database, "ai.scene_recommend_judge")
	_, hasProfile := recommendSettingValue(t, database, "ai.scene_recommend_profile")
	require.False(t, hasJudge)
	require.False(t, hasProfile)
}

func strPtr(v string) *string { return &v }
