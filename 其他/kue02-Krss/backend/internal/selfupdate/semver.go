// Package selfupdate 实现容器内自更新（设计稿 docs/dev/design-更新通道-v1.md §3）：
// 版本号比较、manifest、状态文件、下载校验、安全解包、DB 备份、切换与回滚。
package selfupdate

import (
	"strconv"
	"strings"
)

// CompareVersions 按 SemVer 2.0 比较两个版本号，返回 1（a 更新）/ 0（相等）/ -1（a 更旧）。
//
// 规则：
//   - 忽略开头的 v/V 前缀与首尾空白；
//   - 主.次.修订逐段按数字比较，缺的段补 0（兼容历史四段 tag，如 v1.1.9.1）；
//   - 构建元数据（+sha）不参与优先级；
//   - 同号时正式版 > 预发布版；预发布标识按「.」分段逐段比较：
//     纯数字段按数值比，否则按 ASCII 字典序，数字段优先级低于非数字段；
//     前缀相同时段数多的更大（1.0.0-alpha < 1.0.0-alpha.1）。
func CompareVersions(a, b string) int {
	pa := parseVersion(a)
	pb := parseVersion(b)

	n := len(pa.nums)
	if len(pb.nums) > n {
		n = len(pb.nums)
	}
	for i := 0; i < n; i++ {
		var x, y int
		if i < len(pa.nums) {
			x = pa.nums[i]
		}
		if i < len(pb.nums) {
			y = pb.nums[i]
		}
		if x != y {
			if x > y {
				return 1
			}
			return -1
		}
	}

	// 主版本号相同：正式版 > 预发布版。
	switch {
	case len(pa.pre) == 0 && len(pb.pre) == 0:
		return 0
	case len(pa.pre) == 0:
		return 1
	case len(pb.pre) == 0:
		return -1
	}

	m := len(pa.pre)
	if len(pb.pre) < m {
		m = len(pb.pre)
	}
	for i := 0; i < m; i++ {
		if c := comparePreIdent(pa.pre[i], pb.pre[i]); c != 0 {
			return c
		}
	}
	switch {
	case len(pa.pre) < len(pb.pre):
		return -1
	case len(pa.pre) > len(pb.pre):
		return 1
	default:
		return 0
	}
}

type parsedVersion struct {
	nums []int
	pre  []string
}

func parseVersion(v string) parsedVersion {
	v = NormalizeVersion(v)
	if i := strings.IndexByte(v, '+'); i >= 0 {
		v = v[:i] // 构建元数据不参与比较
	}
	var pre []string
	if i := strings.IndexByte(v, '-'); i >= 0 {
		if suffix := v[i+1:]; suffix != "" {
			pre = strings.Split(suffix, ".")
		}
		v = v[:i]
	}
	parts := strings.Split(v, ".")
	nums := make([]int, 0, len(parts))
	for _, p := range parts {
		n, err := strconv.Atoi(p)
		if err != nil {
			// 非纯数字段（历史容忍）：取前导数字，没有则按 0。
			digits := ""
			for _, r := range p {
				if r < '0' || r > '9' {
					break
				}
				digits += string(r)
			}
			if digits == "" {
				n = 0
			} else if parsed, convErr := strconv.Atoi(digits); convErr == nil {
				n = parsed
			} else {
				n = 0
			}
		}
		nums = append(nums, n)
	}
	return parsedVersion{nums: nums, pre: pre}
}

func comparePreIdent(a, b string) int {
	an, aNum := parseUint(a)
	bn, bNum := parseUint(b)
	switch {
	case aNum && bNum:
		if an == bn {
			return 0
		}
		if an > bn {
			return 1
		}
		return -1
	case aNum:
		// 数字段优先级低于非数字段
		return -1
	case bNum:
		return 1
	default:
		return strings.Compare(a, b)
	}
}

func parseUint(s string) (uint64, bool) {
	if s == "" {
		return 0, false
	}
	for _, r := range s {
		if r < '0' || r > '9' {
			return 0, false
		}
	}
	n, err := strconv.ParseUint(s, 10, 64)
	if err != nil {
		return 0, false
	}
	return n, true
}

// NormalizeVersion 去掉首尾空白与开头的 v/V 前缀，用于比较和展示。
func NormalizeVersion(v string) string {
	v = strings.TrimSpace(v)
	v = strings.TrimPrefix(v, "v")
	v = strings.TrimPrefix(v, "V")
	return v
}

// IsPrerelease 判断版本号是否带 SemVer 预发布后缀（如 1.4.8-dev.46+def / 1.5.0-alpha.1）。
// 稳定通道据此排除预发布形态版本：即使 feed/Release 快照里 prerelease 标记缺失或为 false，
// 版本号本身带预发布后缀也不得作为 stable latest。
func IsPrerelease(v string) bool {
	return len(parseVersion(v).pre) > 0
}

// IsSafeVersion 判断版本号能否安全地当作目录名（长度有限、无路径分隔符、无 ..）。
func IsSafeVersion(v string) bool {
	if v == "" || len(v) > 128 || strings.HasPrefix(v, ".") || strings.Contains(v, "..") {
		return false
	}
	for _, r := range v {
		ok := (r >= '0' && r <= '9') || (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || r == '.' || r == '-' || r == '+'
		if !ok {
			return false
		}
	}
	return true
}

// IsSafeFileName 判断文件名是否只有一层（不能带路径）。
func IsSafeFileName(name string) bool {
	if name == "" || len(name) > 255 || strings.ContainsAny(name, `/\`) || strings.Contains(name, "..") {
		return false
	}
	return name != "." && name != ".."
}