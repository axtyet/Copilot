//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
)

type FolderService interface {
	Create(ctx context.Context, name string, parentID *int64, folderType string) (model.Folder, error)
	List(ctx context.Context) ([]model.Folder, error)
	// Update 改名/改父级；sortOrder 非 nil 时一并写拖动排序（迁移 39）。
	// 只传 sortOrder（name 为空）时视为「纯拖动排序」：只改 sort_order，不动名称与父级。
	Update(ctx context.Context, id int64, name string, parentID *int64, sortOrder *int64) (model.Folder, error)
	UpdateType(ctx context.Context, id int64, folderType string) error
	// UpdateProxyOverride 写文件夹级代理覆盖（迁移 26）：跟随父级 / 走代理 / 直连
	UpdateProxyOverride(ctx context.Context, id int64, update ProxyOverrideUpdate) (model.Folder, error)
	Delete(ctx context.Context, id int64) error
}

type folderService struct {
	folders repository.FolderRepository
	feeds   repository.FeedRepository
}

func NewFolderService(folders repository.FolderRepository, feeds repository.FeedRepository) FolderService {
	return &folderService{folders: folders, feeds: feeds}
}

// detectCycle checks if setting newParentID as parent of id would create a cycle.
func (s *folderService) detectCycle(ctx context.Context, id int64, newParentID *int64) (bool, error) {
	if newParentID == nil {
		return false, nil
	}
	// Direct self-reference
	if *newParentID == id {
		return true, nil
	}
	// Walk up the parent chain to detect indirect cycles
	visited := make(map[int64]bool)
	visited[id] = true

	currentID := newParentID
	for currentID != nil {
		if visited[*currentID] {
			return true, nil // Cycle detected
		}
		visited[*currentID] = true
		folder, err := s.folders.GetByID(ctx, *currentID)
		if err != nil {
			return false, err
		}
		currentID = folder.ParentID
	}
	return false, nil
}

func (s *folderService) Create(ctx context.Context, name string, parentID *int64, folderType string) (model.Folder, error) {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" {
		return model.Folder{}, ErrInvalid
	}
	if folderType == "" {
		folderType = "article"
	}
	if parentID != nil {
		if _, err := s.folders.GetByID(ctx, *parentID); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return model.Folder{}, ErrNotFound
			}
			return model.Folder{}, fmt.Errorf("check parent folder: %w", err)
		}
	}
	if existing, err := s.folders.FindByName(ctx, trimmed, parentID); err != nil {
		return model.Folder{}, fmt.Errorf("check folder name: %w", err)
	} else if existing != nil {
		return model.Folder{}, ErrConflict
	}

	folder, err := s.folders.Create(ctx, trimmed, parentID, folderType)
	if err != nil {
		logger.Error("folder create failed", "module", "service", "action", "create", "resource", "folder", "result", "failed", "error", err)
		return model.Folder{}, err
	}
	logger.Info("folder created", "module", "service", "action", "create", "resource", "folder", "result", "ok", "folder_id", folder.ID)
	publishFolderEvent(plugin.EventFolderCreated, folder)
	return folder, nil
}

func (s *folderService) List(ctx context.Context) ([]model.Folder, error) {
	folders, err := s.folders.List(ctx)
	if err != nil {
		logger.Error("folder list failed", "module", "service", "action", "list", "resource", "folder", "result", "failed", "error", err)
		return nil, err
	}
	return folders, nil
}

func (s *folderService) Update(ctx context.Context, id int64, name string, parentID *int64, sortOrder *int64) (model.Folder, error) {
	trimmed := strings.TrimSpace(name)
	// 纯拖动排序：前端只传 sortOrder、不带 name（拖动排序不想动名称与父级）。
	// 只更新 sort_order，跳过「名称不能为空」校验与父级改动，避免把文件夹挪到根目录。
	if trimmed == "" && sortOrder != nil {
		if _, err := s.folders.GetByID(ctx, id); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return model.Folder{}, ErrNotFound
			}
			return model.Folder{}, fmt.Errorf("get folder: %w", err)
		}
		if err := s.folders.UpdateSortOrder(ctx, id, *sortOrder); err != nil {
			logger.Error("folder sort order update failed", "module", "service", "action", "update", "resource", "folder", "result", "failed", "folder_id", id, "error", err)
			return model.Folder{}, err
		}
		logger.Info("folder sort order updated", "module", "service", "action", "update", "resource", "folder", "result", "ok", "folder_id", id, "sort_order", *sortOrder)
		return s.folders.GetByID(ctx, id)
	}
	if trimmed == "" {
		return model.Folder{}, ErrInvalid
	}
	// Check for cycles (both direct and indirect)
	if hasCycle, err := s.detectCycle(ctx, id, parentID); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Folder{}, ErrNotFound
		}
		return model.Folder{}, fmt.Errorf("check cycle: %w", err)
	} else if hasCycle {
		return model.Folder{}, ErrInvalid
	}
	var parentType string
	if parentID != nil {
		parent, err := s.folders.GetByID(ctx, *parentID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return model.Folder{}, ErrNotFound
			}
			return model.Folder{}, fmt.Errorf("check parent folder: %w", err)
		}
		parentType = parent.Type
	}
	current, err := s.folders.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Folder{}, ErrNotFound
		}
		return model.Folder{}, fmt.Errorf("get folder: %w", err)
	}
	// 与订阅侧对齐：目标父文件夹必须与自身内容类型一致，否则拒绝（防跨类型嵌套）。
	if parentID != nil && parentType != "" && current.Type != "" && parentType != current.Type {
		return model.Folder{}, ErrInvalid
	}
	if existing, err := s.folders.FindByName(ctx, trimmed, parentID); err != nil {
		return model.Folder{}, fmt.Errorf("check folder name: %w", err)
	} else if existing != nil && existing.ID != id {
		return model.Folder{}, ErrConflict
	}

	updated, err := s.folders.Update(ctx, id, trimmed, parentID)
	if err != nil {
		logger.Error("folder update failed", "module", "service", "action", "update", "resource", "folder", "result", "failed", "folder_id", id, "error", err)
		return model.Folder{}, err
	}
	if sortOrder != nil {
		if err := s.folders.UpdateSortOrder(ctx, id, *sortOrder); err != nil {
			logger.Error("folder sort order update failed", "module", "service", "action", "update", "resource", "folder", "result", "failed", "folder_id", id, "error", err)
			return model.Folder{}, err
		}
		updated.SortOrder = int(*sortOrder)
	}
	logger.Info("folder updated", "module", "service", "action", "update", "resource", "folder", "result", "ok", "folder_id", updated.ID)
	publishFolderEvent(plugin.EventFolderUpdated, updated)
	return updated, nil
}

func (s *folderService) UpdateType(ctx context.Context, id int64, folderType string) error {
	folder, err := s.folders.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		return fmt.Errorf("get folder: %w", err)
	}

	// Update folder type
	if err := s.folders.UpdateType(ctx, id, folderType); err != nil {
		logger.Error("folder update type failed", "module", "service", "action", "update", "resource", "folder", "result", "failed", "folder_id", id, "type", folderType, "error", err)
		return err
	}

	// Update all feeds in this folder to the same type using batch operation
	if err := s.feeds.UpdateTypeByFolderID(ctx, id, folderType); err != nil {
		logger.Error("folder update feeds type failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "folder_id", id, "type", folderType, "error", err)
		return fmt.Errorf("update feeds type in folder: %w", err)
	}

	folder.Type = folderType
	publishFolderEvent(plugin.EventFolderUpdated, folder)
	logger.Info("folder type updated", "module", "service", "action", "update", "resource", "folder", "result", "ok", "folder_id", id, "type", folderType)
	return nil
}

// UpdateProxyOverride 写文件夹级代理覆盖（迁移 26）。
// mode：nil = 跟随父级文件夹链 → 全局；proxy = 走代理；direct = 直连。
// config：nil = 用全局那套代理；有值 = 这一个文件夹单独指定（密码传掩码时沿用库里那份）。
func (s *folderService) UpdateProxyOverride(ctx context.Context, id int64, update ProxyOverrideUpdate) (model.Folder, error) {
	folder, err := s.folders.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Folder{}, ErrNotFound
		}
		return model.Folder{}, fmt.Errorf("get folder: %w", err)
	}

	update = normalizeProxyOverrideUpdate(update, folder.ProxyConfig)
	mode, cfg := update.Apply(folder.ProxyMode, folder.ProxyConfig)
	if err := s.folders.UpdateProxyOverride(ctx, id, mode, cfg); err != nil {
		logger.Error("folder proxy override update failed", "module", "service", "action", "update", "resource", "proxy", "result", "failed", "folder_id", id, "error", err)
		return model.Folder{}, err
	}

	folder.ProxyMode = mode
	folder.ProxyConfig = cfg
	// 只记「档位 + 有没有单独指定」：地址与密码一律不进日志
	logger.Info("folder proxy override updated", "module", "service", "action", "update", "resource", "proxy", "result", "ok", "folder_id", id, "mode", ProxyModeToString(mode), "custom_config", cfg.Usable())
	publishFolderEvent(plugin.EventFolderUpdated, folder)
	return folder, nil
}

func (s *folderService) Delete(ctx context.Context, id int64) error {
	folderSnapshot, err := s.folders.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		return fmt.Errorf("get folder: %w", err)
	}

	// 20-2/20-3：先递归删直接子文件夹（含其子孙订阅）。
	// 不这么做的话，子文件夹会被 DB 外键 CASCADE 顺带删掉，
	// 但其订阅的 folder_id 只是 ON DELETE SET NULL 置空 → 订阅跑到根目录。
	all, err := s.folders.List(ctx)
	if err != nil {
		return fmt.Errorf("list folders for delete: %w", err)
	}
	for _, folder := range all {
		if folder.ParentID != nil && *folder.ParentID == id {
			if err := s.Delete(ctx, folder.ID); err != nil {
				return err
			}
		}
	}

	// 同步源托管的订阅只读：文件夹子树（含子文件夹）里只要有插件源订阅就整棵拒绝删除，
	// 避免删到一半才报错留下半删状态。
	subtreeIDs := make(map[int64]bool, len(all))
	subtreeIDs[id] = true
	for changed := true; changed; {
		changed = false
		for _, folder := range all {
			if folder.ParentID != nil && subtreeIDs[*folder.ParentID] && !subtreeIDs[folder.ID] {
				subtreeIDs[folder.ID] = true
				changed = true
			}
		}
	}
	feedsByFolder := make(map[int64][]model.Feed, len(subtreeIDs))
	for folderID := range subtreeIDs {
		feedsInFolder, ferr := s.feeds.List(ctx, &folderID)
		if ferr != nil {
			return fmt.Errorf("list feeds in folder: %w", ferr)
		}
		for _, feed := range feedsInFolder {
			if feed.IsPluginSource() {
				return ErrPluginFeedManaged
			}
		}
		feedsByFolder[folderID] = feedsInFolder
	}

	// Delete all feeds in this folder using batch operation (entries will be cascade deleted by DB)
	feeds := feedsByFolder[id]
	if len(feeds) > 0 {
		feedIDs := make([]int64, len(feeds))
		for i, feed := range feeds {
			feedIDs[i] = feed.ID
		}
		if _, err := s.feeds.DeleteBatch(ctx, feedIDs); err != nil {
			logger.Error("folder delete feeds failed", "module", "service", "action", "delete", "resource", "feed", "result", "failed", "folder_id", id, "count", len(feedIDs), "error", err)
			return fmt.Errorf("delete feeds in folder: %w", err)
		}
		// 文件夹级联删除的订阅也逐条投递 feed.deleted（与直接删订阅同一份公开快照）。
		for _, feed := range feeds {
			publishFeedEvent(plugin.EventFeedDeleted, feed)
		}
	}

	if err := s.folders.Delete(ctx, id); err != nil {
		logger.Error("folder delete failed", "module", "service", "action", "delete", "resource", "folder", "result", "failed", "folder_id", id, "error", err)
		return err
	}
	publishFolderEvent(plugin.EventFolderDeleted, folderSnapshot)
	logger.Info("folder deleted", "module", "service", "action", "delete", "resource", "folder", "result", "ok", "folder_id", id)
	return nil
}
