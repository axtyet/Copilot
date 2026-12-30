package service

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
)

func TestNormalizePluginBadges(t *testing.T) {
	dir := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(dir, "badge.svg"), []byte("<svg/>"), 0o600))

	badges, err := normalizePluginBadges("gh", dir, []plugin.FeedBadgeSpec{
		{ID: " repo ", Label: " 仓库 ", Description: " 仓库徽标说明 ", Icon: "badge.svg", Lifecycle: " oneshot "},
		{ID: "icon-missing", Label: "图标", Description: "图标缺省的徽标说明", Icon: "nope.svg"},
	})
	require.NoError(t, err)
	require.Len(t, badges, 2)
	require.Equal(t, "repo", badges[0].ID)
	require.Equal(t, "仓库", badges[0].Label)
	require.Equal(t, "仓库徽标说明", badges[0].Description)
	require.Equal(t, "/api/plugin-icons/gh/badges/repo", badges[0].Icon)
	require.Equal(t, plugin.FeedBadgeLifecycleOneshot, badges[0].Lifecycle)
	require.Equal(t, "icon-missing", badges[1].ID)
	require.Empty(t, badges[1].Icon, "图标文件缺失时回落插件自身图标")
	require.Equal(t, plugin.FeedBadgeLifecyclePersistent, badges[1].Lifecycle, "省略 lifecycle 等价 persistent")

	// 非法 id / 重复 id / 缺 label / 缺 description 直接拒绝
	_, err = normalizePluginBadges("gh", dir, []plugin.FeedBadgeSpec{{ID: "bad id", Label: "仓库", Description: "说明"}})
	require.Error(t, err)
	_, err = normalizePluginBadges("gh", dir, []plugin.FeedBadgeSpec{
		{ID: "repo", Label: "仓库", Description: "说明"},
		{ID: "repo", Label: "仓库", Description: "说明"},
	})
	require.Error(t, err)
	_, err = normalizePluginBadges("gh", dir, []plugin.FeedBadgeSpec{{ID: "repo", Label: "  ", Description: "说明"}})
	require.ErrorContains(t, err, "缺少 label")
	_, err = normalizePluginBadges("gh", dir, []plugin.FeedBadgeSpec{{ID: "repo", Label: "仓库", Description: "  "}})
	require.ErrorContains(t, err, "缺少 description")
	_, err = normalizePluginBadges("gh", dir, []plugin.FeedBadgeSpec{{ID: "repo", Label: strings.Repeat("长", 65), Description: "说明"}})
	require.ErrorContains(t, err, "label 超过")
	_, err = normalizePluginBadges("gh", dir, []plugin.FeedBadgeSpec{{ID: "repo", Label: "仓库", Description: strings.Repeat("说", 281)}})
	require.ErrorContains(t, err, "description 超过")
	tooMany := make([]plugin.FeedBadgeSpec, maxPluginBadges+1)
	for i := range tooMany {
		tooMany[i] = plugin.FeedBadgeSpec{ID: fmt.Sprintf("badge%d", i), Label: "徽标", Description: "说明"}
	}
	_, err = normalizePluginBadges("gh", dir, tooMany)
	require.ErrorContains(t, err, "超过上限")
	require.Nil(t, func() []plugin.FeedBadgeSpec {
		out, err := normalizePluginBadges("gh", dir, nil)
		require.NoError(t, err)
		return out
	}())

	// 非法 lifecycle（大小写/空白之外的取值）直接拒绝，错误需指向 lifecycle 字段。
	for _, bad := range []string{"always", " once ", "persistent;DROP", "oneshot2"} {
		_, err = normalizePluginBadges("gh", dir, []plugin.FeedBadgeSpec{
			{ID: "repo", Label: "仓库", Description: "说明", Lifecycle: bad},
		})
		require.Error(t, err)
		require.ErrorContains(t, err, "lifecycle")
	}
}
