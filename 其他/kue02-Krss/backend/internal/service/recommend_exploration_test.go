package service

import (
	"testing"

	"github.com/stretchr/testify/require"
)

func bucketCounts(pattern [recommendInterestMixBlock]string) map[string]int {
	out := map[string]int{}
	for _, b := range pattern {
		out[b]++
	}
	return out
}

// 探索程度三档配比：less 8/1/1/0、standard 6/2/1/1、more 4/2/2/2（契约 §3）。
func TestMixPatternForLevel(t *testing.T) {
	less := bucketCounts(mixPatternForLevel(ExplorationLevelLess))
	require.Equal(t, 8, less[interestBucketFamiliar])
	require.Equal(t, 1, less[interestBucketAdjacent])
	require.Equal(t, 1, less[interestBucketChallenging])
	require.Equal(t, 0, less[interestBucketUnfamiliar])

	require.Equal(t, map[string]int{
		interestBucketFamiliar: 6, interestBucketAdjacent: 2, interestBucketChallenging: 1, interestBucketUnfamiliar: 1,
	}, bucketCounts(mixPatternForLevel(ExplorationLevelStandard)))

	require.Equal(t, map[string]int{
		interestBucketFamiliar: 4, interestBucketAdjacent: 2, interestBucketChallenging: 2, interestBucketUnfamiliar: 2,
	}, bucketCounts(mixPatternForLevel(ExplorationLevelMore)))

	// 未知值回落 standard。
	require.Equal(t, mixPatternForLevel(ExplorationLevelStandard), mixPatternForLevel("unknown"))
}
