package service

import (
	"testing"

	"github.com/stretchr/testify/require"
)

func TestValidateStrictSemVer_AcceptsValid(t *testing.T) {
	for _, v := range []string{
		"0.0.1",
		"1.4.9",
		"1.4.9-dev.54",
		"1.4.9-dev.53",
		"1.5.0-alpha.1",
		"1.0.0+build.123",
		"1.4.9-dev.54+abc",
		"2.10.3",
		"",
		"  ",
	} {
		require.NoError(t, ValidateStrictSemVer(v), "v=%q 应放行", v)
	}
}

func TestValidateStrictSemVer_RejectsInvalid(t *testing.T) {
	for _, v := range []string{
		"v1.4.9",     // v 前缀
		"1.4",        // 缺段
		"1.4.9.1",    // 四段
		"1.4.9-",     // 预发布空段
		"1.4.9+",     // 构建元数据空段
		"1..4.9",     // 空段
		"1.4.9-..1",  // 空段
		"1.4.x",      // 非数字
		"01.4.9",     // 前导零
		"1.4.9-01",   // 预发布数字标识符前导零
		"1.4.9 beta", // 空白
		"1.4.9/1",
		"latest",
	} {
		require.Error(t, ValidateStrictSemVer(v), "v=%q 应被拒绝", v)
	}
}
