package service

import (
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
)

func TestProgressiveScopeKeyParsingAndSeasonMetaMerge(t *testing.T) {
	require.Equal(t, int64(101), bilibiliScopeFolderID(model.FavoriteScope{
		Kind:        model.FavoriteScopeKindBilibiliFolder,
		ExternalKey: "folder:owned:101",
	}))
	require.Equal(t, int64(102), bilibiliScopeFolderID(model.FavoriteScope{
		Kind:        model.FavoriteScopeKindBilibiliFolder,
		ExternalKey: "folder:collected:102",
	}))
	require.Equal(t, int64(301), bilibiliSeasonID(model.FavoriteScope{
		Kind:        model.FavoriteScopeKindBilibiliSeason,
		ExternalKey: "season:66:301",
	}))
	merged := mergeBilibiliSeasonMeta(`{"parentFolderId":101,"seasonId":301}`, `{"parentFolderId":102,"seasonId":301}`)
	require.Contains(t, merged, `"parentFolderIds":[101,102]`)
	require.Equal(t, []int64{101, 102}, bilibiliSeasonParentFolderIDs(model.FavoriteScope{
		Kind: model.FavoriteScopeKindBilibiliSeason,
		Meta: merged,
	}))
}
