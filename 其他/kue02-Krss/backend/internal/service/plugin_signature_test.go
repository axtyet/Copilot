package service_test

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

// 插件包签名校验（P4 安全加固）的测试：有效签名通过 / 无效拒绝 / 未知 keyId 拒绝 /
// 强制策略缺签名拒绝 / warn 策略缺签名放行 / 降级拒绝；验不过时旧版本原样保留。

// signingKeypair 生成一对 ed25519 测试密钥。
func signingKeypair(t *testing.T) (ed25519.PrivateKey, ed25519.PublicKey) {
	t.Helper()
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	require.NoError(t, err)
	return priv, pub
}

// signCanonical 按宿主规范串签名：与 service.verifyPackageSignature 同一套字段顺序。
func signCanonical(t *testing.T, priv ed25519.PrivateKey, pluginID, version, platform, shaHex string) string {
	t.Helper()
	msg := []byte(fmt.Sprintf("krss-plugin/v1\nplugin=%s\nversion=%s\nplatform=%s\nsha256=%s\n",
		pluginID, version, platform, shaHex))
	sig := ed25519.Sign(priv, msg)
	return base64.RawURLEncoding.EncodeToString(sig)
}

// marketServerSigned 起一个假市场源：pkg 落 /pkg.zip，registry 条目带签名（或按 sigOverride 造假）。
// missingSig=true 时不带签名字段（测缺签名策略）；priv 为 nil 时必须配 missingSig=true。
func marketServerSigned(t *testing.T, pkg []byte, id, version string, priv ed25519.PrivateKey, missingSig bool, sigOverride map[string]string) *httptest.Server {
	t.Helper()
	var ts *httptest.Server
	ts = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/pkg.zip" {
			_, _ = w.Write(pkg)
			return
		}
		sum := sha256.Sum256(pkg)
		sha := hex.EncodeToString(sum[:])
		platform := map[string]any{"url": ts.URL + "/pkg.zip", "sha256": sha, "size": len(pkg)}
		if !missingSig {
			sig := map[string]string{"alg": "ed25519", "keyId": "test-key", "signature": signCanonical(t, priv, id, version, platformKey(), sha)}
			for k, v := range sigOverride {
				sig[k] = v
			}
			platform["signature"] = sig
		}
		entry := map[string]any{
			"id": id, "name": "测试插件", "description": "签名测试", "version": version,
			"platforms": map[string]any{platformKey(): platform},
		}
		body, err := json.Marshal(map[string]any{"version": 1, "plugins": []any{entry}})
		require.NoError(t, err)
		_, _ = w.Write(body)
	}))
	t.Cleanup(ts.Close)
	return ts
}

// trustTestKey 把测试公钥写进服务设置（等价于宿主配置了信任公钥）。
func trustTestKey(t *testing.T, env *marketTestEnv, pub ed25519.PublicKey) {
	t.Helper()
	keys := map[string]string{"test-key": base64.RawURLEncoding.EncodeToString(pub)}
	raw, err := json.Marshal(keys)
	require.NoError(t, err)
	require.NoError(t, env.settings.Set(context.Background(), "plugin.signing_keys", string(raw)))
}

// TestInstallFromMarket_SignedPackageAccepted 有效签名 + 信任公钥：安装通过，包落盘。
func TestInstallFromMarket_SignedPackageAccepted(t *testing.T) {
	ctx := context.Background()
	priv, pub := signingKeypair(t)
	pkg := pluginZip(t, "sigok", "1.0.0")
	ts := marketServerSigned(t, pkg, "sigok", "1.0.0", priv, false, nil)
	env := newMarketTestEnv(t, ts)
	trustTestKey(t, env, pub)

	items, err := asMarket(t, env.svc).InstallFromMarket(ctx, "sigok", "")
	require.NoError(t, err)
	require.True(t, catalogHas(items, "sigok"))
	_, err = os.Stat(filepath.Join(env.pluginsDir, "sigok", "plugin.json"))
	require.NoError(t, err)
}

// TestInstallFromMarket_SignatureUnknownKeyRejected 签名 keyId 不在信任列表：拒绝，不落盘。
func TestInstallFromMarket_SignatureUnknownKeyRejected(t *testing.T) {
	ctx := context.Background()
	priv, _ := signingKeypair(t)
	pkg := pluginZip(t, "sigunknown", "1.0.0")
	ts := marketServerSigned(t, pkg, "sigunknown", "1.0.0", priv, false, nil)
	env := newMarketTestEnv(t, ts)
	// 信任列表里故意不放这把公钥（keyId 对不上）。

	_, err := asMarket(t, env.svc).InstallFromMarket(ctx, "sigunknown", "")
	require.ErrorIs(t, err, service.ErrPluginSignatureUnknownKey)
	_, statErr := os.Stat(filepath.Join(env.pluginsDir, "sigunknown"))
	require.True(t, os.IsNotExist(statErr), "验不过不该落盘")
}

// TestInstallFromMarket_SignatureTamperedRejected 签名被改写（坏签名）：拒绝。
func TestInstallFromMarket_SignatureTamperedRejected(t *testing.T) {
	ctx := context.Background()
	priv, pub := signingKeypair(t)
	pkg := pluginZip(t, "sigtamper", "1.0.0")
	ts := marketServerSigned(t, pkg, "sigtamper", "1.0.0", priv, false,
		map[string]string{"signature": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"})
	env := newMarketTestEnv(t, ts)
	trustTestKey(t, env, pub)

	_, err := asMarket(t, env.svc).InstallFromMarket(ctx, "sigtamper", "")
	require.ErrorIs(t, err, service.ErrPluginSignatureInvalid)
	_, statErr := os.Stat(filepath.Join(env.pluginsDir, "sigtamper"))
	require.True(t, os.IsNotExist(statErr))
}

// TestInstallFromMarket_EnforceRejectsMissingSignature 强制策略下缺签名拒绝。
func TestInstallFromMarket_EnforceRejectsMissingSignature(t *testing.T) {
	ctx := context.Background()
	_, pub := signingKeypair(t)
	pkg := pluginZip(t, "sigmissing", "1.0.0")
	ts := marketServerSigned(t, pkg, "sigmissing", "1.0.0", nil, true, nil)
	env := newMarketTestEnv(t, ts)
	trustTestKey(t, env, pub)
	require.NoError(t, env.settings.Set(ctx, "plugin.signing_policy", "enforce"))

	_, err := asMarket(t, env.svc).InstallFromMarket(ctx, "sigmissing", "")
	require.ErrorIs(t, err, service.ErrPluginSignatureMissing)
	_, statErr := os.Stat(filepath.Join(env.pluginsDir, "sigmissing"))
	require.True(t, os.IsNotExist(statErr))
}

// TestInstallFromMarket_WarnAllowsMissingSignature 默认 warn 策略：未签名放行（与既有 sha256 口径一致）。
func TestInstallFromMarket_WarnAllowsMissingSignature(t *testing.T) {
	ctx := context.Background()
	pkg := pluginZip(t, "sigwarn", "1.0.0")
	ts := marketServerSigned(t, pkg, "sigwarn", "1.0.0", nil, true, nil)
	env := newMarketTestEnv(t, ts)

	items, err := asMarket(t, env.svc).InstallFromMarket(ctx, "sigwarn", "")
	require.NoError(t, err)
	require.True(t, catalogHas(items, "sigwarn"))
}

// registerBuiltinTestKey 把测试公钥注册为内置可信公钥；返回清理函数（删条目，避免污染其它用例）。
func registerBuiltinTestKey(t *testing.T, pub ed25519.PublicKey) {
	t.Helper()
	service.RegisterBuiltinTrustedSigningKey("test-key", pub)
	t.Cleanup(func() { service.RegisterBuiltinTrustedSigningKey("test-key", nil) })
}

// TestInstallFromMarket_DefaultEnforceWhenBuiltinKeyPresent 配了内置可信公钥、未显式设策略时，
// 缺省策略自动收紧到 enforce：未签名包拒绝。
func TestInstallFromMarket_DefaultEnforceWhenBuiltinKeyPresent(t *testing.T) {
	ctx := context.Background()
	_, pub := signingKeypair(t)
	pkg := pluginZip(t, "sigbuiltin", "1.0.0")
	ts := marketServerSigned(t, pkg, "sigbuiltin", "1.0.0", nil, true, nil)
	env := newMarketTestEnv(t, ts)
	registerBuiltinTestKey(t, pub)

	_, err := asMarket(t, env.svc).InstallFromMarket(ctx, "sigbuiltin", "")
	require.ErrorIs(t, err, service.ErrPluginSignatureMissing)
	_, statErr := os.Stat(filepath.Join(env.pluginsDir, "sigbuiltin"))
	require.True(t, os.IsNotExist(statErr))
}

// TestInstallFromMarket_ExplicitWarnOverridesBuiltinKey 显式 warn 优先于缺省推导：
// 即便配了内置公钥，warn 策略下未签名包仍放行。
func TestInstallFromMarket_ExplicitWarnOverridesBuiltinKey(t *testing.T) {
	ctx := context.Background()
	_, pub := signingKeypair(t)
	pkg := pluginZip(t, "sigwarnbuiltin", "1.0.0")
	ts := marketServerSigned(t, pkg, "sigwarnbuiltin", "1.0.0", nil, true, nil)
	env := newMarketTestEnv(t, ts)
	registerBuiltinTestKey(t, pub)
	require.NoError(t, env.settings.Set(ctx, "plugin.signing_policy", "warn"))

	items, err := asMarket(t, env.svc).InstallFromMarket(ctx, "sigwarnbuiltin", "")
	require.NoError(t, err)
	require.True(t, catalogHas(items, "sigwarnbuiltin"))
}

// TestInstallFromMarket_ExplicitOffAllowsMissingSignature 显式 off：未签名包静默放行。
func TestInstallFromMarket_ExplicitOffAllowsMissingSignature(t *testing.T) {
	ctx := context.Background()
	pkg := pluginZip(t, "sigoff", "1.0.0")
	ts := marketServerSigned(t, pkg, "sigoff", "1.0.0", nil, true, nil)
	env := newMarketTestEnv(t, ts)
	require.NoError(t, env.settings.Set(ctx, "plugin.signing_policy", "off"))

	items, err := asMarket(t, env.svc).InstallFromMarket(ctx, "sigoff", "")
	require.NoError(t, err)
	require.True(t, catalogHas(items, "sigoff"))
}

// TestInstallFromMarket_BuiltinKeySignatureAccepted 内置公钥验签通过的包正常安装。
func TestInstallFromMarket_BuiltinKeySignatureAccepted(t *testing.T) {
	ctx := context.Background()
	priv, pub := signingKeypair(t)
	pkg := pluginZip(t, "sigbuiltinsign", "1.0.0")
	ts := marketServerSigned(t, pkg, "sigbuiltinsign", "1.0.0", priv, false, nil)
	env := newMarketTestEnv(t, ts)
	registerBuiltinTestKey(t, pub)

	items, err := asMarket(t, env.svc).InstallFromMarket(ctx, "sigbuiltinsign", "")
	require.NoError(t, err)
	require.True(t, catalogHas(items, "sigbuiltinsign"))
}

// TestInstallFromMarket_SignatureFailureKeepsOldVersion 验签失败发生在归档之前：
// 旧版本目录 / 设置 / 插件数据原样保留，清单仍显示旧版本。
func TestInstallFromMarket_SignatureFailureKeepsOldVersion(t *testing.T) {
	ctx := context.Background()
	priv, _ := signingKeypair(t)
	pkg := pluginZip(t, "sigrollback", "2.0.0")
	ts := marketServerSigned(t, pkg, "sigrollback", "2.0.0", priv, false, nil)
	env := newMarketTestEnv(t, ts)
	// 信任列表不放公钥 → 验签拒（unknown key），复现「已装旧版 + 新包验不过」。
	seedOldPlugin(t, env, "sigrollback", "1.0.0", map[string]string{"device_key": "user-kept"})
	require.NoError(t, env.data.Put(ctx, "sigrollback", "state", "cursor", "abc123", 0))
	items, err := env.svc.Catalog(ctx)
	require.NoError(t, err)
	require.Equal(t, "1.0.0", catalogVersion(items, "sigrollback"))

	_, err = asMarket(t, env.svc).InstallFromMarket(ctx, "sigrollback", "")
	require.ErrorIs(t, err, service.ErrPluginSignatureUnknownKey)

	require.Equal(t, "1.0.0", manifestVersion(t, filepath.Join(env.pluginsDir, "sigrollback")), "验不过旧目录不该动")
	require.Equal(t, "user-kept", readSettingsForTest(t, filepath.Join(env.pluginsDir, "sigrollback", "settings.json"))["device_key"])
	data, derr := env.data.Get(ctx, "sigrollback", "state", "cursor", 0)
	require.NoError(t, derr)
	require.Equal(t, "abc123", data)
	items, err = env.svc.Catalog(ctx)
	require.NoError(t, err)
	require.Equal(t, "1.0.0", catalogVersion(items, "sigrollback"), "清单仍显示旧版本")
}

// TestInstallFromMarket_DowngradeBlocked 已装 2.0.0、源 1.0.0：拒绝降级，旧版本不动。
func TestInstallFromMarket_DowngradeBlocked(t *testing.T) {
	ctx := context.Background()
	priv, pub := signingKeypair(t)
	pkg := pluginZip(t, "sigdown", "1.0.0")
	ts := marketServerSigned(t, pkg, "sigdown", "1.0.0", priv, false, nil)
	env := newMarketTestEnv(t, ts)
	trustTestKey(t, env, pub)
	seedOldPlugin(t, env, "sigdown", "2.0.0", map[string]string{"device_key": "user-kept"})

	_, err := asMarket(t, env.svc).InstallFromMarket(ctx, "sigdown", "")
	require.ErrorIs(t, err, service.ErrPluginDowngradeBlocked)
	require.Equal(t, "2.0.0", manifestVersion(t, filepath.Join(env.pluginsDir, "sigdown")))
	require.Equal(t, "user-kept", readSettingsForTest(t, filepath.Join(env.pluginsDir, "sigdown", "settings.json"))["device_key"])
}

// TestInstallFromMarket_SameVersionReinstallAllowed 同版本重装允许（不降级）。
func TestInstallFromMarket_SameVersionReinstallAllowed(t *testing.T) {
	ctx := context.Background()
	priv, pub := signingKeypair(t)
	pkg := pluginZip(t, "sigreinstall", "1.0.0")
	ts := marketServerSigned(t, pkg, "sigreinstall", "1.0.0", priv, false, nil)
	env := newMarketTestEnv(t, ts)
	trustTestKey(t, env, pub)
	seedOldPlugin(t, env, "sigreinstall", "1.0.0", map[string]string{"device_key": "user-kept"})

	items, err := asMarket(t, env.svc).InstallFromMarket(ctx, "sigreinstall", "")
	require.NoError(t, err)
	require.True(t, catalogHas(items, "sigreinstall"))
}
