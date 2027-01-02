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

// 兼容问题代码（前端据此挑选中英文原因文案，不在前端重写版本比较规则）。
const (
	PluginCompatSDKMajor   = "sdk_major"
	PluginCompatSDKMinor   = "sdk_minor"
	PluginCompatSDKTooOld  = "sdk_too_old"
	PluginCompatHostTooOld = "host_too_old"
	// PluginCompatVersionInvalid 声明的版本号不是合法 SemVer（形状非法，无法参与比较）。
	PluginCompatVersionInvalid = "version_invalid"
)

// PluginCompatIssue 一条不满足的版本要求：只下结构化事实，文案由调用方按界面语言组织。
type PluginCompatIssue struct {
	Code            string `json:"code"`
	RequiredVersion string `json:"requiredVersion"`
	CurrentVersion  string `json:"currentVersion"`
}

// PluginCompatibility 插件相对当前宿主的版本兼容状态。
type PluginCompatibility struct {
	Compatible bool                `json:"compatible"`
	Issues     []PluginCompatIssue `json:"issues,omitempty"`
}

// CheckPluginCompatibility 汇总插件声明的 SDK / 最低宿主版本与当前宿主的全部冲突。
// 判定规则与 checkPluginCompat 共用同一组 helper，避免界面提示与安装拦截口径漂移。
func CheckPluginCompatibility(sdkVersion, minHostVersion string) PluginCompatibility {
	issues := make([]PluginCompatIssue, 0, 2)
	if v := strings.TrimSpace(sdkVersion); v != "" && ValidateStrictSemVer(v) != nil {
		issues = append(issues, PluginCompatIssue{
			Code:            PluginCompatVersionInvalid,
			RequiredVersion: v,
			CurrentVersion:  plugin.SDKVersion,
		})
	} else if issue := sdkCompatIssue(sdkVersion); issue != nil {
		issues = append(issues, *issue)
	}
	if v := strings.TrimSpace(minHostVersion); v != "" && ValidateStrictSemVer(v) != nil {
		issues = append(issues, PluginCompatIssue{
			Code:            PluginCompatVersionInvalid,
			RequiredVersion: v,
			CurrentVersion:  config.AppVersion,
		})
	} else if issue := hostCompatIssue(minHostVersion); issue != nil {
		issues = append(issues, *issue)
	}
	return PluginCompatibility{Compatible: len(issues) == 0, Issues: issues}
}

// checkPluginCompat 校验插件声明的 SDK 版本与最低宿主版本。
//
// 兼容口径（向后优先）：
//   - `sdkVersion` / `minHostVersion` 缺省 = 声明该字段之前的旧插件，按现状放行，不阻断；
//   - 显式声明后才校验：宿主内嵌 SDK 低于要求、major 不匹配（0.x 连 minor 都视为破坏性），
//     或宿主应用版本低于 minHostVersion 时拒绝安装/更新，并给出明确提示。
func checkPluginCompat(sdkVersion, minHostVersion string) error {
	// 形状校验先于兼容性比较：非法 SemVer 直接拒收，避免拿怪版本号去做分段数值比较。
	if err := ValidateStrictSemVer(sdkVersion); err != nil {
		return err
	}
	if err := ValidateStrictSemVer(minHostVersion); err != nil {
		return err
	}
	if v := strings.TrimSpace(sdkVersion); v != "" {
		if err := checkSDKCompat(v); err != nil {
			return err
		}
	}
	if issue := hostCompatIssue(minHostVersion); issue != nil {
		return fmt.Errorf("%w: 插件需要宿主 v%s，当前宿主 v%s",
			ErrPluginIncompatibleHost, issue.RequiredVersion, issue.CurrentVersion)
	}
	return nil
}

// checkSDKCompat 判定宿主内嵌 SDK 是否满足插件声明的 sdkVersion。
//
// 规则：major 必须一致；要求版本不能高于宿主；0.x 阶段允许 [SDKMinCompatibleVersion, 宿主]
// 向后兼容窗口，低于基线按不兼容拒绝；其余 patch 段向前兼容（宿主 SDK 更新即可）。
func checkSDKCompat(required string) error {
	issue := sdkCompatIssue(required)
	if issue == nil {
		return nil
	}
	switch issue.Code {
	case PluginCompatSDKMajor:
		return fmt.Errorf("%w: SDK major 不匹配（需要 v%s，当前 v%s）",
			ErrPluginIncompatibleSDK, issue.RequiredVersion, issue.CurrentVersion)
	case PluginCompatSDKMinor:
		return fmt.Errorf("%w: SDK 0.x minor 不匹配（需要 v%s，当前 v%s）",
			ErrPluginIncompatibleSDK, issue.RequiredVersion, issue.CurrentVersion)
	default:
		return fmt.Errorf("%w: 插件需要 SDK v%s，当前宿主内置 SDK v%s",
			ErrPluginIncompatibleSDK, issue.RequiredVersion, issue.CurrentVersion)
	}
}

// sdkCompatIssue 返回 SDK 版本冲突；空声明或满足要求返回 nil。
//
// 兼容口径：major 必须一致；要求版本不能高于宿主 SDK。SemVer 0.x 阶段允许一个向后兼容窗口：
// 插件声明版本落在 [SDKMinCompatibleVersion, 宿主 SDK] 内即兼容，低于基线按 sdk_minor 拒绝；
// 1.x 及以后 major 相同即走 patch 向前兼容。
func sdkCompatIssue(raw string) *PluginCompatIssue {
	required := strings.TrimSpace(raw)
	if required == "" {
		return nil
	}
	host := plugin.SDKVersion
	hostMajor, _, _ := semverParts(host)
	reqMajor, _, _ := semverParts(required)
	if hostMajor != reqMajor {
		return &PluginCompatIssue{
			Code:            PluginCompatSDKMajor,
			RequiredVersion: required,
			CurrentVersion:  host,
		}
	}
	if compareVersions(host, required) < 0 {
		return &PluginCompatIssue{
			Code:            PluginCompatSDKTooOld,
			RequiredVersion: required,
			CurrentVersion:  host,
		}
	}
	// SemVer 0.x：低于兼容基线视为破坏性不兼容；窗口内（含基线）放行。
	if hostMajor == 0 && compareVersions(required, plugin.SDKMinCompatibleVersion) < 0 {
		return &PluginCompatIssue{
			Code:            PluginCompatSDKMinor,
			RequiredVersion: required,
			CurrentVersion:  host,
		}
	}
	return nil
}

// hostCompatIssue 返回最低宿主版本冲突；空声明或满足要求返回 nil。
func hostCompatIssue(raw string) *PluginCompatIssue {
	required := strings.TrimSpace(raw)
	if required == "" || compareVersions(config.AppVersion, required) >= 0 {
		return nil
	}
	return &PluginCompatIssue{
		Code:            PluginCompatHostTooOld,
		RequiredVersion: required,
		CurrentVersion:  config.AppVersion,
	}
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
