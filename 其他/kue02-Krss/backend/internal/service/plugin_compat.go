package service

import (
	"errors"
	"fmt"
	"strconv"
	"strings"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/config"
)

// 插件与宿主 / SDK 版本不兼容时返回的错误。安装、更新时校验；字段缺省的存量旧插件不拦截。
var (
	// ErrPluginIncompatibleSDK 插件声明的 SDK 版本与宿主内置 SDK 对不上（major / 0.x minor 不匹配，或宿主 SDK 过旧）。
	ErrPluginIncompatibleSDK = errors.New("插件与宿主内置 SDK 版本不兼容")
	// ErrPluginIncompatibleHost 插件要求的最低宿主版本高于当前宿主版本。
	ErrPluginIncompatibleHost = errors.New("插件需要更新版本的宿主")
)

// checkPluginCompat 校验插件声明的 SDK 版本与最低宿主版本。
//
// 兼容口径（向后优先）：
//   - `sdkVersion` / `minHostVersion` 缺省 = 声明该字段之前的旧插件，按现状放行，不阻断；
//   - 显式声明后才校验：宿主内嵌 SDK 低于要求、major 不匹配（0.x 连 minor 都视为破坏性），
//     或宿主应用版本低于 minHostVersion 时拒绝安装/更新，并给出明确提示。
func checkPluginCompat(sdkVersion, minHostVersion string) error {
	if v := strings.TrimSpace(sdkVersion); v != "" {
		if err := checkSDKCompat(v); err != nil {
			return err
		}
	}
	if v := strings.TrimSpace(minHostVersion); v != "" {
		if compareVersions(config.AppVersion, v) < 0 {
			return fmt.Errorf("%w: 插件需要宿主 v%s，当前宿主 v%s",
				ErrPluginIncompatibleHost, v, config.AppVersion)
		}
	}
	return nil
}

// checkSDKCompat 判定宿主内嵌 SDK 是否满足插件声明的 sdkVersion。
//
// 规则：宿主 SDK major 必须与要求一致；0.x 阶段 minor 也视为破坏性变更，必须相等；
// 其余 patch 段向前兼容（宿主 SDK 更新即可）。
func checkSDKCompat(required string) error {
	host := plugin.SDKVersion
	hostMajor, hostMinor, _ := semverParts(host)
	reqMajor, reqMinor, _ := semverParts(required)
	if hostMajor != reqMajor {
		return fmt.Errorf("%w: SDK major 不匹配（需要 v%s，当前 v%s）",
			ErrPluginIncompatibleSDK, required, host)
	}
	// SemVer 0.y.z：minor 升级视为破坏性变更，0.x 之间不互通。
	if hostMajor == 0 && hostMinor != reqMinor {
		return fmt.Errorf("%w: SDK 0.x minor 不匹配（需要 v%s，当前 v%s）",
			ErrPluginIncompatibleSDK, required, host)
	}
	if compareVersions(host, required) < 0 {
		return fmt.Errorf("%w: 插件需要 SDK v%s，当前宿主内置 SDK v%s",
			ErrPluginIncompatibleSDK, required, host)
	}
	return nil
}

// semverParts 取版本号的 major/minor/patch 整数；容忍 `v` 前缀与预发布/构建元数据后缀。
// 解析失败的段按 0 处理（compareVersions 已先做过整体比较，这里只用于分段判等）。
func semverParts(v string) (major, minor, patch int) {
	v = strings.TrimSpace(v)
	v = strings.TrimPrefix(v, "v")
	v = strings.SplitN(v, "-", 2)[0]
	v = strings.SplitN(v, "+", 2)[0]
	parts := strings.Split(v, ".")
	num := func(s string) int {
		n, _ := strconv.Atoi(strings.TrimSpace(s))
		return n
	}
	switch len(parts) {
	case 3:
		patch = num(parts[2])
		fallthrough
	case 2:
		minor = num(parts[1])
		fallthrough
	case 1:
		major = num(parts[0])
	}
	return major, minor, patch
}
