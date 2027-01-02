package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/plugin"
)

const favoritePublicAccountsKey = "favorites.public_accounts"

var (
	ErrFavoritePublicUnsupported     = errors.New("该来源暂不支持公开主页拉取")
	ErrFavoritePublicInvalidInput    = errors.New("无法识别主页地址")
	ErrFavoritePublicAccountNotFound = errors.New("公开来源不存在")
	ErrFavoriteAccountNotFound       = errors.New("收藏账号不存在")
)

// FavoritePublicAccount 通过插件来源拉取的公开账号/收藏夹来源（免登录）。
// Input 保留用户输入的主页或路由，结构兼容旧记录（ID/Input/Label/Name/Avatar/UID/Routes）。
type FavoritePublicAccount struct {
	ID     string `json:"id"`
	Source string `json:"source"`
	Input  string `json:"input"`
	Label  string `json:"label"`
	// Name / Avatar 是公开主页在平台上的真实昵称和头像（添加或刷新时解析，失败留空由 Label 兜底）。
	Name      string    `json:"name,omitempty"`
	Avatar    string    `json:"avatar,omitempty"`
	UID       string    `json:"uid,omitempty"`
	Routes    []string  `json:"routes"`
	CreatedAt time.Time `json:"createdAt"`
}

func (s *favoriteService) loadPublicAccounts(ctx context.Context) ([]FavoritePublicAccount, error) {
	if s.settings == nil {
		return nil, nil
	}
	setting, err := s.settings.Get(ctx, favoritePublicAccountsKey)
	if err != nil {
		return nil, err
	}
	if setting == nil || strings.TrimSpace(setting.Value) == "" {
		return nil, nil
	}
	var accounts []FavoritePublicAccount
	if err := json.Unmarshal([]byte(setting.Value), &accounts); err != nil {
		return nil, fmt.Errorf("解析公开收藏来源失败: %w", err)
	}
	return accounts, nil
}

func (s *favoriteService) savePublicAccounts(ctx context.Context, accounts []FavoritePublicAccount) error {
	if s.settings == nil {
		return errors.New("设置存储不可用")
	}
	if len(accounts) == 0 {
		return s.settings.Delete(ctx, favoritePublicAccountsKey)
	}
	data, err := json.Marshal(accounts)
	if err != nil {
		return err
	}
	return s.settings.Set(ctx, favoritePublicAccountsKey, string(data))
}

func (s *favoriteService) ListPublicAccounts(ctx context.Context) ([]FavoritePublicAccount, error) {
	s.publicMu.Lock()
	defer s.publicMu.Unlock()
	accounts, err := s.loadPublicAccounts(ctx)
	if err != nil {
		return nil, err
	}
	if accounts == nil {
		accounts = []FavoritePublicAccount{}
	}
	return accounts, nil
}

func (s *favoriteService) AddPublicAccount(ctx context.Context, source, input, label string) (FavoritePublicAccount, error) {
	// 公开主页账号必须由插件来源解析（favorites.write 门禁在桥接内完成）。
	bridge := pluginExtBridge()
	if bridge == nil || !isPluginFavoriteSource(source) {
		return FavoritePublicAccount{}, ErrFavoritePublicInvalidInput
	}
	spec, err := bridge.ParsePublicAccount(ctx, source, input, label)
	if err != nil {
		return FavoritePublicAccount{}, err
	}
	account := FavoritePublicAccount{
		ID:     spec.ID,
		Source: spec.Source,
		Input:  spec.Input,
		Label:  spec.Label,
		Name:   spec.Name,
		Avatar: spec.Avatar,
		UID:    spec.UID,
		Routes: spec.Routes,
	}
	s.publicMu.Lock()
	defer s.publicMu.Unlock()
	accounts, err := s.loadPublicAccounts(ctx)
	if err != nil {
		return FavoritePublicAccount{}, err
	}
	for i := range accounts {
		if accounts[i].ID == account.ID {
			accounts[i].Name = account.Name
			accounts[i].Avatar = account.Avatar
			accounts[i].Routes = account.Routes
			_ = s.savePublicAccounts(ctx, accounts)
			return accounts[i], nil
		}
	}
	account.CreatedAt = s.now()
	accounts = append(accounts, account)
	if err := s.savePublicAccounts(ctx, accounts); err != nil {
		return FavoritePublicAccount{}, err
	}
	return account, nil
}

// refreshPublicAccountProfile 刷新某个公开主页账号的昵称/头像并落盘，返回更新后的账号。
// 插件来源走插件公开主页 provider；非插件来源原样返回。
func (s *favoriteService) refreshPublicAccountProfile(ctx context.Context, account FavoritePublicAccount) FavoritePublicAccount {
	if bridge := pluginExtBridge(); bridge != nil && isPluginFavoriteSource(account.Source) {
		spec := plugin.FavoritePublicAccountSpec{
			ID: account.ID, Source: account.Source, Input: account.Input, Label: account.Label,
			Name: account.Name, Avatar: account.Avatar, UID: account.UID, Routes: account.Routes,
		}
		refreshed, err := bridge.RefreshPublicAccount(ctx, account.Source, spec)
		if err != nil {
			return account
		}
		account.Name = refreshed.Name
		account.Avatar = refreshed.Avatar
		account.UID = refreshed.UID
		account.Routes = refreshed.Routes
		s.publicMu.Lock()
		defer s.publicMu.Unlock()
		accounts, err := s.loadPublicAccounts(ctx)
		if err != nil {
			return account
		}
		for i := range accounts {
			if accounts[i].ID == account.ID && accounts[i].Source == account.Source {
				accounts[i] = account
				_ = s.savePublicAccounts(ctx, accounts)
				break
			}
		}
	}
	return account
}

func (s *favoriteService) DeletePublicAccount(ctx context.Context, accountID string) error {
	var removed FavoritePublicAccount
	// 先在 publicMu 内摘掉账号并落盘，释放 publicMu 后再取来源同步锁清理数据：
	// 避免与「持来源同步锁 → 读取公开账号」的同步路径形成 ABBA 死锁。
	err := func() error {
		s.publicMu.Lock()
		defer s.publicMu.Unlock()
		accounts, err := s.loadPublicAccounts(ctx)
		if err != nil {
			return err
		}
		kept := make([]FavoritePublicAccount, 0, len(accounts))
		found := false
		for _, account := range accounts {
			if account.ID == accountID {
				found = true
				removed = account
				continue
			}
			kept = append(kept, account)
		}
		if !found {
			return ErrFavoritePublicAccountNotFound
		}
		return s.savePublicAccounts(ctx, kept)
	}()
	if err != nil {
		return err
	}
	if _, err := s.DeleteAccountData(ctx, removed.Source, removed.ID); err != nil {
		return fmt.Errorf("清理已删除公开账号的收藏数据失败: %w", err)
	}
	return nil
}

// DeleteAccountData 删除账号时清理该账号收藏数据。
// 与整来源同步 / 单账号刷新 / 后台补齐共用来源同步锁，避免「同步或后台页正在写入 →
// 删除刚清完 → 被写入的收藏和范围又复活」的竞态；删除拿到锁后清理的一定是最终状态。
func (s *favoriteService) DeleteAccountData(ctx context.Context, source, accountKey string) (int64, error) {
	accountKey = strings.TrimSpace(accountKey)
	if accountKey == "" {
		return 0, nil
	}
	source = strings.TrimSpace(source)
	mu := s.sourceSyncMutex(source)
	mu.Lock()
	defer mu.Unlock()
	return s.repo.DeleteAccountData(ctx, source, accountKey)
}
