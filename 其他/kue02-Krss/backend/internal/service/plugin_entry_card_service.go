package service

import (
	"context"
	"encoding/json"
	"strconv"
	"sync"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"

	"krss/backend/pkg/logger"
)

// entryCardDecorateTimeout 单个卡片装饰插件的时间上限（并发跑，总耗时≈最慢那个的上限）。
const entryCardDecorateTimeout = 2 * time.Second

// entryCardDecorateMaxEntries 单次询问交给插件的条目数上限；前端按 ≤200 分片调用。
const entryCardDecorateMaxEntries = 200

// EntryCardDecorations 批量聚合所有「启用 + 注册了 entry.card.decorate 能力 + 已授权」插件返回的
// 条目卡片装饰决定。设计口径与正文装饰一致：装饰是锦上添花，列表展示是主路径——
// 单个插件超时 / 报错 / 报文坏都只跳过并留日志，不许把列表卡住；空输入返回非 nil 空 map。
//
// 合并规则：同一插件的结果按 entryId 落位；多个插件都装饰同一条目时先到先得，冲突不覆盖。
// 宿主只接受 kind=blur，其它 kind（含未来新增的）一律忽略。
func (s *pluginService) EntryCardDecorations(ctx context.Context, entryIDs []int64) (map[int64]plugin.EntryCardDecoration, error) {
	out := make(map[int64]plugin.EntryCardDecoration)

	// 去重 + 剔除非正数 + 截断到上限。
	seen := make(map[int64]bool, len(entryIDs))
	ids := make([]int64, 0, len(entryIDs))
	for _, id := range entryIDs {
		if id <= 0 || seen[id] {
			continue
		}
		seen[id] = true
		if len(ids) >= entryCardDecorateMaxEntries {
			break
		}
		ids = append(ids, id)
	}
	if len(ids) == 0 {
		return out, nil
	}

	targets, err := s.lookupEntryCardTargets(ctx, ids)
	if err != nil || len(targets) == 0 {
		return out, nil
	}

	// 候选插件：启用 + 注册了该能力 + 已授权。InvokeCapability 内部会再门禁一遍，这里先筛掉不参与并发的。
	type candidate struct {
		id   string
		meta plugin.Meta
	}
	var candidates []candidate
	for _, m := range s.registry.Plugins() {
		if !s.registry.Enabled(m.ID) {
			continue
		}
		if !s.registry.HasCapability(m.ID, plugin.PermissionEntryCardDecorate) {
			continue
		}
		if !m.Builtin && s.grants != nil &&
			!permissionAllowed(s.effectivePermissions(ctx, m), plugin.PermissionEntryCardDecorate) {
			continue
		}
		candidates = append(candidates, candidate{id: m.ID, meta: m})
	}
	if len(candidates) == 0 {
		return out, nil
	}

	payload, err := json.Marshal(plugin.EntryCardDecorateRequest{Entries: targets})
	if err != nil {
		return out, nil
	}

	// 各插件并发跑：互不等待，谁慢谁自己超时。
	results := make([][]entryCardDecorationResult, len(candidates))
	var wg sync.WaitGroup
	for i, cand := range candidates {
		wg.Add(1)
		go func(i int, pluginID string) {
			defer wg.Done()
			callCtx, cancel := context.WithTimeout(ctx, entryCardDecorateTimeout)
			defer cancel()

			res, err := s.InvokeCapability(callCtx, pluginID, plugin.PermissionEntryCardDecorate, payload)
			if err != nil {
				logger.Warn("entry card decorate invoke failed",
					"module", "service", "action", "entry_card_decorate", "resource", "plugin", "result", "skipped",
					"pluginId", pluginID, "error", err)
				return
			}
			var resp plugin.EntryCardDecorateResponse
			if !decodeProviderPayload(res.Payload, &resp) {
				logger.Warn("entry card decorate response decode failed",
					"module", "service", "action", "entry_card_decorate", "resource", "plugin", "result", "dropped",
					"pluginId", pluginID)
				return
			}
			results[i] = parseEntryCardDecorations(resp)
		}(i, cand.id)
	}
	wg.Wait()

	for _, items := range results {
		for _, item := range items {
			if _, exists := out[item.id]; exists {
				continue // 先到先得，冲突不覆盖
			}
			out[item.id] = item.dec
		}
	}
	return out, nil
}

// entryCardDecorationResult 一条已通过校验的装饰决定。
type entryCardDecorationResult struct {
	id  int64
	dec plugin.EntryCardDecoration
}

// parseEntryCardDecorations 解析插件应答：只接受 blur 与合法十进制条目 id，其余丢弃。
func parseEntryCardDecorations(resp plugin.EntryCardDecorateResponse) []entryCardDecorationResult {
	out := make([]entryCardDecorationResult, 0, len(resp.Decorations))
	for rawID, dec := range resp.Decorations {
		if dec.Kind != plugin.EntryCardDecorationBlur {
			continue
		}
		id, err := strconv.ParseInt(rawID, 10, 64)
		if err != nil || id <= 0 {
			continue
		}
		out = append(out, entryCardDecorationResult{id: id, dec: dec})
	}
	return out
}

// lookupEntryCardTargets 把条目 id 解析成交给插件的最小目标；查不到的 id 不进入 targets。
func (s *pluginService) lookupEntryCardTargets(ctx context.Context, ids []int64) ([]plugin.EntryCardTarget, error) {
	if s.entries == nil {
		return nil, nil
	}
	type byIDsReader interface {
		GetByIDs(ctx context.Context, ids []int64) ([]model.Entry, error)
	}

	var entries []model.Entry
	if reader, ok := s.entries.(byIDsReader); ok {
		e, err := reader.GetByIDs(ctx, ids)
		if err != nil {
			return nil, err
		}
		entries = e
	} else {
		entries = make([]model.Entry, 0, len(ids))
		for _, id := range ids {
			e, err := s.entries.GetByID(ctx, id)
			if err != nil {
				continue
			}
			entries = append(entries, e)
		}
	}

	out := make([]plugin.EntryCardTarget, 0, len(entries))
	for _, e := range entries {
		out = append(out, plugin.EntryCardTarget{ID: e.ID, FeedID: e.FeedID})
	}
	return out, nil
}
