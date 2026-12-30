package service

import (
	"errors"
	"fmt"
	"regexp"
	"strings"
)

// 插件兼容声明（sdkVersion / minHostVersion）的版本号严格校验。
// 比较口径走 selfupdate.CompareVersions（容忍 v 前缀等历史形态）；这里只管「清单里写的版本号
// 形状是否合法」，非法时安装 / 上传 / 展示应给出明确错误，而不是静默通过或崩溃。

var ErrPluginVersionInvalid = errors.New("版本号不是合法 SemVer")

// strictSemverRe 严格 SemVer 2.0.0：MAJOR.MINOR.PATCH 三段数字，可附 -prerelease / +build。
// 禁 v 前缀、四段、缺段、空段与非法字符；预发布数字标识符禁前导零，其余段允许字母数字 - 与点分隔。
var strictSemverRe = regexp.MustCompile(
	`^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)` +
		`(?:-((?:0|[1-9]\d*|[0-9A-Za-z-]*[A-Za-z-][0-9A-Za-z-]*)(?:\.(?:0|[1-9]\d*|[0-9A-Za-z-]*[A-Za-z-][0-9A-Za-z-]*))*))?` +
		`(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$`,
)

// ValidateStrictSemVer 校验严格 SemVer 2.0.0。空串放行（缺省 = 声明字段之前的旧插件，向后兼容）。
func ValidateStrictSemVer(raw string) error {
	v := strings.TrimSpace(raw)
	if v == "" {
		return nil
	}
	if strictSemverRe.MatchString(v) {
		return nil
	}
	return fmt.Errorf("%w: %q", ErrPluginVersionInvalid, v)
}
