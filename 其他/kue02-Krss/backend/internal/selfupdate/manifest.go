package selfupdate

import (
	"encoding/hex"
	"encoding/json"
	"fmt"
)

// Manifest 是一个版本运行包的元数据（CI 打包脚本生成，见 scripts/package-release.sh）。
type Manifest struct {
	Channel       string          `json:"channel"`
	Version       string          `json:"version"`
	Commit        string          `json:"commit"`
	BuiltAt       string          `json:"builtAt"`
	SchemaVersion int             `json:"schemaVersion"`
	Assets        []ManifestAsset `json:"assets"`
	Notes         string          `json:"notes"`
}

// ManifestAsset 一个架构的运行包。
type ManifestAsset struct {
	Arch   string `json:"arch"`
	Name   string `json:"name"`
	Size   int64  `json:"size"`
	SHA256 string `json:"sha256"`
}

// ParseManifest 解析并校验 manifest.json。
func ParseManifest(data []byte) (*Manifest, error) {
	var m Manifest
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, fmt.Errorf("decode manifest: %w", err)
	}
	if err := m.Validate(); err != nil {
		return nil, err
	}
	return &m, nil
}

// Validate 检查 manifest 是否合法（版本号/架构/文件名会进路径与 URL，必须严格校验）。
func (m *Manifest) Validate() error {
	if !IsSafeVersion(m.Version) {
		return fmt.Errorf("manifest: invalid version %q", m.Version)
	}
	if m.Channel != "stable" && m.Channel != "dev" {
		return fmt.Errorf("manifest: invalid channel %q", m.Channel)
	}
	if len(m.Assets) == 0 {
		return fmt.Errorf("manifest: no assets")
	}
	for _, a := range m.Assets {
		if !IsSafeArch(a.Arch) {
			return fmt.Errorf("manifest: invalid arch %q", a.Arch)
		}
		if !IsSafeFileName(a.Name) {
			return fmt.Errorf("manifest: invalid asset name %q", a.Name)
		}
		if a.Size <= 0 {
			return fmt.Errorf("manifest: invalid size %d for %s", a.Size, a.Name)
		}
		if len(a.SHA256) != 64 {
			return fmt.Errorf("manifest: invalid sha256 for %s", a.Name)
		}
		if _, err := hex.DecodeString(a.SHA256); err != nil {
			return fmt.Errorf("manifest: invalid sha256 for %s: %w", a.Name, err)
		}
	}
	return nil
}

// IsSafeArch 只接受已知 Linux 架构名。
func IsSafeArch(arch string) bool {
	switch arch {
	case "amd64", "arm64", "arm", "386":
		return true
	}
	return false
}

// AssetFor 找当前架构对应的运行包。
func (m *Manifest) AssetFor(arch string) (ManifestAsset, bool) {
	if m == nil {
		return ManifestAsset{}, false
	}
	for _, a := range m.Assets {
		if a.Arch == arch {
			return a, true
		}
	}
	return ManifestAsset{}, false
}