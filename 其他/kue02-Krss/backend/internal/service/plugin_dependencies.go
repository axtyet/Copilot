package service

import (
	"fmt"
	"sort"
	"strings"

	"github.com/kue02/krss/sdk/plugin"
)

// 插件依赖（manifest "dependencies"）的解析、状态与门禁。
//
// 口径（与成熟插件平台一致的「声明式依赖 + 宿主门禁」）：
//   - 依赖声明只来自磁盘 manifest（宿主信任边界），挂到 Meta.Dependencies；
//   - 启用前：必选依赖必须已安装 + 已启用 + 版本 ≥ minVersion，且依赖图不能成环；
//   - 停用/卸载前：被其他已启用插件必选依赖的插件拒绝停用/卸载（可选依赖不阻塞）；
//   - 清单接口返回解析后的状态（installed/enabled/version/satisfied/code），UI 只展示不重算。

// 依赖状态码。
const (
	PluginDependencyOK       = "ok"       // 已安装、已启用、版本满足
	PluginDependencyMissing  = "missing"  // 未安装
	PluginDependencyDisabled = "disabled" // 已安装但未启用
	PluginDependencyVersion  = "version"  // 已安装、已启用但版本低于 minVersion
)

// PluginDependencyStatus 一条依赖按当前清单解析后的状态（JSON 出参给前端与诊断）。
type PluginDependencyStatus struct {
	ID         string `json:"id"`
	Name       string `json:"name,omitempty"`
	MinVersion string `json:"minVersion,omitempty"`
	Optional   bool   `json:"optional,omitempty"`
	Installed  bool   `json:"installed"`
	Enabled    bool   `json:"enabled"`
	Version    string `json:"version,omitempty"`
	// Satisfied 依赖是否满足（可选依赖缺失/未启用/版本不足也视为满足，不阻塞启用）。
	Satisfied bool   `json:"satisfied"`
	Code      string `json:"code"`
}

// NormalizePluginDependencies 校验并归一化 manifest.dependencies：
//   - id 去空白、必须匹配插件 id 字符集（pluginPackageIDPattern），不能等于自身，不能重复；
//   - minVersion 必须为空或严格 SemVer；
//   - 返回全新切片（空 = nil），保持声明顺序。
func NormalizePluginDependencies(ownerID string, deps []plugin.PluginDependency) ([]plugin.PluginDependency, error) {
	if len(deps) == 0 {
		return nil, nil
	}
	out := make([]plugin.PluginDependency, 0, len(deps))
	seen := make(map[string]bool, len(deps))
	for _, raw := range deps {
		id := strings.TrimSpace(raw.ID)
		minVersion := strings.TrimSpace(raw.MinVersion)
		if id == "" || !pluginPackageIDPattern.MatchString(id) {
			return nil, fmt.Errorf("dependencies 含非法插件 id %q", raw.ID)
		}
		if ownerID != "" && id == ownerID {
			return nil, fmt.Errorf("依赖不能指向自己（%s）", id)
		}
		if seen[id] {
			return nil, fmt.Errorf("依赖 %s 重复声明", id)
		}
		seen[id] = true
		if err := ValidateStrictSemVer(minVersion); err != nil {
			return nil, fmt.Errorf("依赖 %s 的 minVersion %v", id, err)
		}
		out = append(out, plugin.PluginDependency{ID: id, MinVersion: minVersion, Optional: raw.Optional})
	}
	return out, nil
}

// ResolvePluginDependencies 按当前清单解析依赖状态（纯函数；清单出参 / 诊断 / 门禁共用）。
func ResolvePluginDependencies(meta plugin.Meta, items []plugin.CatalogItem) []PluginDependencyStatus {
	if len(meta.Dependencies) == 0 {
		return nil
	}
	byID := make(map[string]plugin.CatalogItem, len(items))
	for _, it := range items {
		byID[it.ID] = it
	}
	out := make([]PluginDependencyStatus, 0, len(meta.Dependencies))
	for _, dep := range meta.Dependencies {
		st := PluginDependencyStatus{
			ID:         dep.ID,
			MinVersion: strings.TrimSpace(dep.MinVersion),
			Optional:   dep.Optional,
			Code:       PluginDependencyMissing,
		}
		if target, ok := byID[dep.ID]; ok {
			st.Installed = true
			st.Name = strings.TrimSpace(target.Name)
			st.Version = strings.TrimSpace(target.Version)
			st.Enabled = target.Enabled
			switch {
			case !st.Enabled:
				st.Code = PluginDependencyDisabled
			case st.MinVersion != "" && compareVersions(st.Version, st.MinVersion) < 0:
				st.Code = PluginDependencyVersion
			default:
				st.Code = PluginDependencyOK
				st.Satisfied = true
			}
		}
		// 可选依赖永不阻塞；状态码仍保留真实原因（missing/disabled/version）供 UI 说明。
		if st.Optional {
			st.Satisfied = true
		}
		out = append(out, st)
	}
	return out
}

// CheckPluginEnableDependencies 启用门禁：item 的全部必选依赖必须满足，且依赖图不能成环。
// item 必须来自同一份 items 快照（真实实现传注册表 Catalog）。
func CheckPluginEnableDependencies(item plugin.CatalogItem, items []plugin.CatalogItem) error {
	statuses := ResolvePluginDependencies(item.Meta, items)
	missing := make([]string, 0, len(statuses))
	for _, st := range statuses {
		if st.Optional || st.Code == PluginDependencyOK {
			continue
		}
		label := st.Name
		if label == "" {
			label = st.ID
		}
		if st.MinVersion != "" {
			label += " ≥ v" + st.MinVersion
		}
		switch st.Code {
		case PluginDependencyMissing:
			missing = append(missing, label+"（未安装）")
		case PluginDependencyDisabled:
			missing = append(missing, label+"（未启用）")
		case PluginDependencyVersion:
			missing = append(missing, label+"（当前 v"+st.Version+"，版本过低）")
		default:
			missing = append(missing, label)
		}
	}
	if len(missing) > 0 {
		return fmt.Errorf("%w：%s", ErrPluginDependencyUnsatisfied, strings.Join(missing, "；"))
	}
	if cycle := findPluginDependencyCycle(item.ID, items); len(cycle) > 0 {
		return fmt.Errorf("%w：%s", ErrPluginDependencyCycle, strings.Join(cycle, " → "))
	}
	return nil
}

// CheckPluginDependents 停用 / 卸载门禁：被其他已启用插件必选依赖时拒绝。
func CheckPluginDependents(pluginID string, items []plugin.CatalogItem) error {
	dependents := make([]string, 0)
	for _, it := range items {
		if it.ID == pluginID || !it.Enabled {
			continue
		}
		for _, dep := range it.Dependencies {
			if dep.ID == pluginID && !dep.Optional {
				name := strings.TrimSpace(it.Name)
				if name == "" {
					name = it.ID
				}
				dependents = append(dependents, name)
				break
			}
		}
	}
	if len(dependents) == 0 {
		return nil
	}
	sort.Strings(dependents)
	return fmt.Errorf("%w：%s", ErrPluginRequiredByDependents, strings.Join(dependents, "、"))
}

// findPluginDependencyCycle 从 startID 出发沿「必选依赖」找环；返回环路径（首尾同 id），无环返回 nil。
// 可选依赖不参与成环判定（它不要求目标启用，不构成启用顺序约束）。
func findPluginDependencyCycle(startID string, items []plugin.CatalogItem) []string {
	byID := make(map[string]plugin.CatalogItem, len(items))
	for _, it := range items {
		byID[it.ID] = it
	}
	if _, ok := byID[startID]; !ok {
		return nil
	}
	path := make([]string, 0, 4)
	pos := make(map[string]int)
	var dfs func(id string) []string
	dfs = func(id string) []string {
		if idx, seen := pos[id]; seen {
			cycle := append([]string(nil), path[idx:]...)
			return append(cycle, id)
		}
		it, ok := byID[id]
		if !ok {
			return nil
		}
		pos[id] = len(path)
		path = append(path, id)
		for _, dep := range it.Dependencies {
			if dep.Optional {
				continue
			}
			if _, exists := byID[dep.ID]; !exists {
				continue
			}
			if cycle := dfs(dep.ID); cycle != nil {
				return cycle
			}
		}
		delete(pos, id)
		path = path[:len(path)-1]
		return nil
	}
	return dfs(startID)
}
