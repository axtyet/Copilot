package service

import (
	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
)

// 宿主事件发射小工具（entry / feed / folder / filter 各服务共用）。
// 总线未装配（单测 / 精简启动）时零开销直接返回；Active 判断与 publishEntryCreated 同口径。

func emitPluginEvent(name string, payload any) {
	bus := PluginEventBusFn()
	if bus == nil || !bus.Active() {
		return
	}
	bus.Publish(name, payload)
}

// publishEntryStateEvent 投递 entry.read / unread / starred / unstarred。
//   - ids 非空：单条 / 批量操作（feedID 已知时带上）；
//   - all=true 且 ids 为空：一键「全部已读」等按范围操作（feedID / folderID 0 = 不限定）。
func publishEntryStateEvent(read bool, eventRead, eventUnread string, entryIDs []int64, feedID, folderID int64, all bool) {
	name := eventUnread
	if read {
		name = eventRead
	}
	// 契约：EntryIDs 为去重后的列表（保持首次出现顺序）；nil / 空保持 nil。
	var uniqueIDs []int64
	if len(entryIDs) > 0 {
		seen := make(map[int64]struct{}, len(entryIDs))
		uniqueIDs = make([]int64, 0, len(entryIDs))
		for _, id := range entryIDs {
			if _, dup := seen[id]; dup {
				continue
			}
			seen[id] = struct{}{}
			uniqueIDs = append(uniqueIDs, id)
		}
	}
	payload := plugin.EventEntriesStatePayload{
		EntryIDs: uniqueIDs,
		FeedID:   feedID,
		FolderID: folderID,
		All:      all,
	}
	emitPluginEvent(name, payload)
}

func publishFeedEvent(name string, feed model.Feed) {
	emitPluginEvent(name, plugin.EventFeedPayload{Feed: sanitizeFeedForEvent(feed)})
}

func publishFolderEvent(name string, folder model.Folder) {
	emitPluginEvent(name, plugin.EventFolderPayload{Folder: sanitizeFolderForEvent(folder)})
}

func publishFilterEvent(name string, filter model.Filter) {
	emitPluginEvent(name, plugin.EventFilterPayload{Filter: sanitizeFilterForEvent(filter)})
}

// publishEntriesBulkChanged 批量入库完成后发一次汇总事件（OPML 导入 / 备份恢复等），
// 不逐条 entry.created；Count 是本路径入库的记录条数，Source 是不含路径与敏感信息的最小标识。
func publishEntriesBulkChanged(op string, count int, source string) {
	emitPluginEvent(plugin.EventEntriesBulkChanged, plugin.EventEntriesBulkChangedPayload{
		Op:     op,
		Count:  count,
		Source: source,
	})
}

// sanitizeFeedForEvent 事件载荷只保留公开安全字段：订阅里的代理密码/用户名、MCP 连接配置、
// 同步源插件额外字段（可能含远端密钥）与抓取错误详情（可能带鉴权 URL）一律剥离，不外发给订阅者。
// 代理的类型/主机/端口保留，便于插件知道订阅配置变了，但不含凭证。
func sanitizeFeedForEvent(feed model.Feed) model.Feed {
	if feed.ProxyConfig != nil {
		pc := *feed.ProxyConfig
		pc.Username = ""
		pc.Password = ""
		feed.ProxyConfig = &pc
	}
	feed.MCPConfig = nil
	feed.SyncFields = nil
	feed.ErrorMessage = nil
	return feed
}

// sanitizeFolderForEvent 同 feed：剥离文件夹级代理覆盖里的用户名/密码。
func sanitizeFolderForEvent(folder model.Folder) model.Folder {
	if folder.ProxyConfig != nil {
		pc := *folder.ProxyConfig
		pc.Username = ""
		pc.Password = ""
		folder.ProxyConfig = &pc
	}
	return folder
}

// sanitizeFilterActionsForEvent 事件载荷里的规则动作：剥离 webhook 地址（可能带 token）与
// 插件动作的私有配置（可能是密钥/回调地址），只保留插件名 + 动作名。
func sanitizeFilterActionsForEvent(a model.FilterActions) model.FilterActions {
	a.WebhookURL = ""
	if len(a.PluginActions) > 0 {
		refs := make([]model.PluginActionRef, len(a.PluginActions))
		for i, ref := range a.PluginActions {
			refs[i] = model.PluginActionRef{Plugin: ref.Plugin, Action: ref.Action}
		}
		a.PluginActions = refs
	}
	return a
}

func sanitizeFilterForEvent(filter model.Filter) model.Filter {
	filter.Actions = sanitizeFilterActionsForEvent(filter.Actions)
	filter.LastError = nil
	return filter
}

// int64PtrValue 安全解引用可空 id（nil → 0）。
func int64PtrValue(v *int64) int64 {
	if v == nil {
		return 0
	}
	return *v
}
