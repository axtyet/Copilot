package db_test

import (
	"database/sql"
	"encoding/json"
	"testing"

	"krss/backend/internal/db"

	"github.com/stretchr/testify/require"
	_ "modernc.org/sqlite"
)

const appearanceContentTypesKey = "appearance.content_types"
const appearancePodcastMarker = "migration.appearance_add_podcast"
const appearanceRecommendedMarker = "migration.appearance_add_recommended"
const appearanceAllviewMarker = "migration.appearance_add_allview"

func readAppearanceTypes(t *testing.T, database *sql.DB) []string {
	t.Helper()
	var raw string
	require.NoError(t, database.QueryRow(`SELECT value FROM settings WHERE key = ?`, appearanceContentTypesKey).Scan(&raw))
	var list []string
	require.NoError(t, json.Unmarshal([]byte(raw), &list))
	return list
}

func appearanceTypesCount(t *testing.T, database *sql.DB) int {
	t.Helper()
	var count int
	require.NoError(t, database.QueryRow(`SELECT COUNT(*) FROM settings WHERE key = ?`, appearanceContentTypesKey).Scan(&count))
	return count
}

func appearanceMarkerSet(t *testing.T, database *sql.DB, marker string) bool {
	t.Helper()
	var count int
	require.NoError(t, database.QueryRow(`SELECT COUNT(*) FROM settings WHERE key = ?`, marker).Scan(&count))
	return count > 0
}

func resetAppearanceSetting(t *testing.T, database *sql.DB, marker, rawList string) {
	t.Helper()
	_, err := database.Exec(`DELETE FROM settings WHERE key IN (?, ?)`, marker, appearanceContentTypesKey)
	require.NoError(t, err)
	if rawList == "" {
		return
	}
	_, err = database.Exec(
		`INSERT INTO settings (key, value, updated_at) VALUES (?, ?, '2026-01-01T00:00:00Z')`,
		appearanceContentTypesKey, rawList,
	)
	require.NoError(t, err)
}

// 老库已保存的列表缺 podcast：迁移只补一次到末尾，已有顺序不被打乱，marker 落下。
func TestMigrate_AppearanceAddPodcast_MissingAppendedOnce(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_podcast_missing?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	resetAppearanceSetting(t, database, appearancePodcastMarker, `["article","social"]`)

	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"article", "social", "podcast"}, readAppearanceTypes(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearancePodcastMarker))
}

// 既有列表已含 podcast：迁移原样保留，顺序不动。
func TestMigrate_AppearanceAddPodcast_KeepsExistingOrder(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_podcast_order?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	resetAppearanceSetting(t, database, appearancePodcastMarker, `["video","podcast","article"]`)

	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"video", "podcast", "article"}, readAppearanceTypes(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearancePodcastMarker))
}

// 幂等：marker 已落下后再跑迁移，即使用户后来隐藏了 podcast 也不会被重新补回。
func TestMigrate_AppearanceAddPodcast_Idempotent(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_podcast_idempotent?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	resetAppearanceSetting(t, database, appearancePodcastMarker, `["article","social"]`)

	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"article", "social", "podcast"}, readAppearanceTypes(t, database))

	// 用户在设置里隐藏播客后，再次升级跑迁移，列表保持原样。
	_, err = database.Exec(`UPDATE settings SET value = '["article","social"]' WHERE key = ?`, appearanceContentTypesKey)
	require.NoError(t, err)
	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"article", "social"}, readAppearanceTypes(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearancePodcastMarker))
}

// 从未保存过外观设置：podcast 迁移不新建空列表，只落 marker。
func TestMigrate_AppearanceAddPodcast_NoSettingDoesNotCreate(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_podcast_missing_setting?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	resetAppearanceSetting(t, database, appearancePodcastMarker, "")

	require.NoError(t, db.Migrate(database))
	require.Zero(t, appearanceTypesCount(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearancePodcastMarker))
}

// 老库已保存的列表缺 recommended：迁移只补一次到最前，其余项相对顺序不变，marker 落下。
func TestMigrate_AppearanceAddRecommended_PrependedOnce(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_recommended_missing?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	resetAppearanceSetting(t, database, appearanceRecommendedMarker, `["article","social"]`)

	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"recommended", "article", "social"}, readAppearanceTypes(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearanceRecommendedMarker))
}

// 既有列表已含 recommended：迁移原样保留，顺序不动。
func TestMigrate_AppearanceAddRecommended_KeepsExistingOrder(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_recommended_order?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	resetAppearanceSetting(t, database, appearanceRecommendedMarker, `["video","recommended","article"]`)

	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"video", "recommended", "article"}, readAppearanceTypes(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearanceRecommendedMarker))
}

// 幂等：marker 已落下后再跑迁移，即使用户后来隐藏了 recommended 也不会被重新补回。
func TestMigrate_AppearanceAddRecommended_Idempotent(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_recommended_idempotent?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	resetAppearanceSetting(t, database, appearanceRecommendedMarker, `["article","social"]`)

	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"recommended", "article", "social"}, readAppearanceTypes(t, database))

	// 用户在设置里隐藏推荐后，再次升级跑迁移，列表保持原样。
	_, err = database.Exec(`UPDATE settings SET value = '["article","social"]' WHERE key = ?`, appearanceContentTypesKey)
	require.NoError(t, err)
	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"article", "social"}, readAppearanceTypes(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearanceRecommendedMarker))
}

// 从未保存过外观设置：recommended 迁移不新建空列表，只落 marker。
func TestMigrate_AppearanceAddRecommended_NoSettingDoesNotCreate(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_recommended_missing_setting?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	resetAppearanceSetting(t, database, appearanceRecommendedMarker, "")

	require.NoError(t, db.Migrate(database))
	require.Zero(t, appearanceTypesCount(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearanceRecommendedMarker))
}

// 老库两项都缺：68 把 podcast 补到末尾，69 把 recommended 插到最前，相对顺序保留且只跑一次。
func TestMigrate_AppearancePodcastAndRecommended_OldDatabase(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_old_db?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	_, err = database.Exec(`DELETE FROM settings WHERE key IN (?, ?)`, appearancePodcastMarker, appearanceRecommendedMarker)
	require.NoError(t, err)
	_, err = database.Exec(
		`INSERT INTO settings (key, value, updated_at) VALUES (?, '["article","social"]', '2026-01-01T00:00:00Z')`,
		appearanceContentTypesKey,
	)
	require.NoError(t, err)

	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"recommended", "article", "social", "podcast"}, readAppearanceTypes(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearancePodcastMarker))
	require.True(t, appearanceMarkerSet(t, database, appearanceRecommendedMarker))
}

// 老库已保存的列表缺 allview 且含 favorites：迁移把 allview 插到 favorites 正上方，其余项相对顺序不变，marker 落下。
func TestMigrate_AppearanceAddAllview_InsertBeforeFavorites(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_allview_missing?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	resetAppearanceSetting(t, database, appearanceAllviewMarker, `["article","favorites","social"]`)

	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"article", "allview", "favorites", "social"}, readAppearanceTypes(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearanceAllviewMarker))
}

// 老库列表缺 allview 且不含 favorites：迁移追加到末尾。
func TestMigrate_AppearanceAddAllview_AppendedWithoutFavorites(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_allview_no_favorites?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	resetAppearanceSetting(t, database, appearanceAllviewMarker, `["article","social"]`)

	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"article", "social", "allview"}, readAppearanceTypes(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearanceAllviewMarker))
}

// 既有列表已含 allview（自定义顺序）：迁移原样保留，顺序不动。
func TestMigrate_AppearanceAddAllview_KeepsExistingOrder(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_allview_order?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	resetAppearanceSetting(t, database, appearanceAllviewMarker, `["video","allview","article"]`)

	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"video", "allview", "article"}, readAppearanceTypes(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearanceAllviewMarker))
}

// 幂等：marker 已落下后再跑迁移，即使用户后来隐藏了 allview 也不会被重新补回。
func TestMigrate_AppearanceAddAllview_Idempotent(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_allview_idempotent?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	resetAppearanceSetting(t, database, appearanceAllviewMarker, `["article","social"]`)

	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"article", "social", "allview"}, readAppearanceTypes(t, database))

	// 用户在设置里隐藏全部视图后，再次升级跑迁移，列表保持原样。
	_, err = database.Exec(`UPDATE settings SET value = '["article","social"]' WHERE key = ?`, appearanceContentTypesKey)
	require.NoError(t, err)
	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"article", "social"}, readAppearanceTypes(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearanceAllviewMarker))
}

// 从未保存过外观设置：allview 迁移不新建空列表，只落 marker。
func TestMigrate_AppearanceAddAllview_NoSettingDoesNotCreate(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_allview_missing_setting?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	resetAppearanceSetting(t, database, appearanceAllviewMarker, "")

	require.NoError(t, db.Migrate(database))
	require.Zero(t, appearanceTypesCount(t, database))
	require.True(t, appearanceMarkerSet(t, database, appearanceAllviewMarker))
}

// 老库 favorites 与 allview 两项都缺：63 先把 favorites 追加到末尾，93 再把 allview 插到 favorites 之前，
// 其余项相对顺序保留且各只跑一次。
func TestMigrate_AppearanceFavoritesAndAllview_OldDatabase(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearance_favorites_allview_old?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	_, err = database.Exec(
		`DELETE FROM settings WHERE key IN (?, ?, ?)`,
		"migration.appearance_add_favorites", appearanceAllviewMarker, appearanceContentTypesKey,
	)
	require.NoError(t, err)
	_, err = database.Exec(
		`INSERT INTO settings (key, value, updated_at) VALUES (?, '["article","social"]', '2026-01-01T00:00:00Z')`,
		appearanceContentTypesKey,
	)
	require.NoError(t, err)

	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"article", "social", "allview", "favorites"}, readAppearanceTypes(t, database))
	require.True(t, appearanceMarkerSet(t, database, "migration.appearance_add_favorites"))
	require.True(t, appearanceMarkerSet(t, database, appearanceAllviewMarker))
}
