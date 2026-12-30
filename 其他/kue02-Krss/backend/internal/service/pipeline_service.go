package service

import (
	"context"
	"sort"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/pkg/logger"
)

// 流水线编排（P4-5）：按固定阶段顺序调度插件处理器；逐阶段超时、panic 恢复、错误隔离，
// 单个插件失败只记日志并跳过，绝不影响主流程。

const defaultPipelineStageTimeout = 2 * time.Second

// PipelineRunner 宿主侧流水线编排器。
type PipelineRunner struct {
	registry     *plugin.Registry
	stageTimeout time.Duration
}

// PipelineOption 可选装配。
type PipelineOption func(*PipelineRunner)

// WithPipelineStageTimeout 覆盖单阶段超时（默认 2s）。
func WithPipelineStageTimeout(d time.Duration) PipelineOption {
	return func(r *PipelineRunner) {
		if d > 0 {
			r.stageTimeout = d
		}
	}
}

// NewPipelineRunner 造编排器。registry 可为 nil（不跑任何阶段，原样返回）。
func NewPipelineRunner(registry *plugin.Registry, opts ...PipelineOption) *PipelineRunner {
	r := &PipelineRunner{registry: registry, stageTimeout: defaultPipelineStageTimeout}
	for _, opt := range opts {
		opt(r)
	}
	return r
}

// RunEntry 在指定阶段上依次跑各插件的条目处理器，返回处理后的条目。
// 任一插件出错 / panic / 超时都隔离：跳过它，继续下一个，条目保持上一步结果。
func (r *PipelineRunner) RunEntry(ctx context.Context, stage string, feed model.Feed, entry model.Entry) model.Entry {
	return r.RunContext(ctx, stage, feed, entry).Entry
}

// RunContext 跑指定阶段，返回处理后的完整上下文（含插件回填的决策字段）。
// 与 RunEntry 同一套隔离纪律：超时 / panic / 错误都只影响本次调用，上下文保持上一步结果。
func (r *PipelineRunner) RunContext(ctx context.Context, stage string, feed model.Feed, entry model.Entry) plugin.PipelineContext {
	req := plugin.PipelineContext{Stage: stage, Feed: feed, Entry: entry}
	if r == nil || r.registry == nil || !plugin.ValidPipelineStage(stage) {
		return req
	}
	stagesByPlugin := r.registry.PipelineStagesByPlugin()
	pluginIDs := make([]string, 0, len(stagesByPlugin))
	for id := range stagesByPlugin {
		pluginIDs = append(pluginIDs, id)
	}
	sort.Strings(pluginIDs)

	for _, pluginID := range pluginIDs {
		if ctx.Err() != nil {
			break
		}
		for _, st := range stagesByPlugin[pluginID] {
			if st == nil || st.StageName() != stage {
				continue
			}
			req = r.runOneContext(ctx, pluginID, st, req)
		}
	}
	return req
}

// runOneContext 跑单个插件的单个阶段，超时 / panic / 错误全部隔离到本次调用。
func (r *PipelineRunner) runOneContext(ctx context.Context, pluginID string, st plugin.PipelineStage, req plugin.PipelineContext) (out plugin.PipelineContext) {
	out = req
	stageCtx, cancel := context.WithTimeout(ctx, r.stageTimeout)
	defer cancel()
	defer func() {
		if p := recover(); p != nil {
			logger.Error("plugin pipeline stage panic recovered",
				"module", "service", "action", "pipeline", "stage", st.StageName(),
				"plugin", pluginID, "panic", p)
		}
	}()

	var err error
	out, err = st.Process(stageCtx, req)
	if err != nil {
		logger.Warn("plugin pipeline stage failed",
			"module", "service", "action", "pipeline", "stage", st.StageName(),
			"plugin", pluginID, "error", err)
		return req
	}
	return out
}

// RunFetchRequest 跑 fetch.request 阶段，返回请求改写与「跳过本次抓取」判定。
// 无插件 / 全部失败时返回零值与 skip=false（沿用原抓取行为，零回归）。
func (r *PipelineRunner) RunFetchRequest(ctx context.Context, feed model.Feed) (plugin.FetchRequestOverride, bool) {
	var out plugin.FetchRequestOverride
	skip := false
	if r == nil || r.registry == nil {
		return out, false
	}
	res := r.RunContext(ctx, plugin.StageFetchRequest, feed, model.Entry{})
	if res.FetchRequest != nil {
		if strings.TrimSpace(res.FetchRequest.URL) != "" {
			out.URL = strings.TrimSpace(res.FetchRequest.URL)
		}
		if len(res.FetchRequest.Headers) > 0 {
			out.Headers = res.FetchRequest.Headers
		}
		skip = res.FetchRequest.Skip
	}
	return out, skip
}

// RunFetchResponse 跑 fetch.response 阶段，返回接受 / 拒绝判定。
// 返回 accept=nil 表示插件未表态（沿用宿主默认判定）；reason 为拒绝原因。
func (r *PipelineRunner) RunFetchResponse(ctx context.Context, feed model.Feed, entry model.Entry, statusCode int, bodyHead string) (*bool, string) {
	if r == nil || r.registry == nil {
		return nil, ""
	}
	req := plugin.PipelineContext{
		Stage:              plugin.StageFetchResponse,
		Feed:               feed,
		Entry:              entry,
		ResponseStatusCode: statusCode,
		ResponseBodyHead:   bodyHead,
	}
	res := r.runAll(ctx, plugin.StageFetchResponse, req)
	if res.FetchResponse == nil {
		return nil, ""
	}
	return res.FetchResponse.Accept, res.FetchResponse.RejectReason
}

// RunExtract 跑 extract 阶段，返回清洗 / 改写后的条目正文。
func (r *PipelineRunner) RunExtract(ctx context.Context, feed model.Feed, entry model.Entry) model.Entry {
	return r.RunEntry(ctx, plugin.StageExtract, feed, entry)
}

// RankEntries 跑 rank 阶段并按插件回填的权重稳定排序：权重数值越大越靠前，
// 未表态（权重 nil）的条目保持原相对顺序；无插件 / 全部失败时原样返回（零回归）。
func (r *PipelineRunner) RankEntries(ctx context.Context, feed model.Feed, entries []model.Entry) []model.Entry {
	if r == nil || r.registry == nil || len(entries) == 0 {
		return entries
	}
	type weighted struct {
		entry  model.Entry
		weight float64
		has    bool
		index  int
	}
	items := make([]weighted, len(entries))
	for i, e := range entries {
		res := r.RunContext(ctx, plugin.StageRank, feed, e)
		w := weighted{entry: e, index: i}
		if res.RankWeight != nil {
			w.weight = *res.RankWeight
			w.has = true
		}
		items[i] = w
	}
	sort.SliceStable(items, func(a, b int) bool {
		if items[a].has != items[b].has {
			return items[a].has // 表态的排前面
		}
		if items[a].has && items[a].weight != items[b].weight {
			return items[a].weight > items[b].weight
		}
		return items[a].index < items[b].index
	})
	out := make([]model.Entry, len(entries))
	for i, w := range items {
		out[i] = w.entry
	}
	return out
}

// runAll 跑某阶段全部插件，返回聚合后的上下文（供需要把宿主注入字段带进上下文的阶段复用）。
func (r *PipelineRunner) runAll(ctx context.Context, stage string, req plugin.PipelineContext) plugin.PipelineContext {
	if r == nil || r.registry == nil || !plugin.ValidPipelineStage(stage) {
		return req
	}
	stagesByPlugin := r.registry.PipelineStagesByPlugin()
	pluginIDs := make([]string, 0, len(stagesByPlugin))
	for id := range stagesByPlugin {
		pluginIDs = append(pluginIDs, id)
	}
	sort.Strings(pluginIDs)
	for _, pluginID := range pluginIDs {
		if ctx.Err() != nil {
			break
		}
		for _, st := range stagesByPlugin[pluginID] {
			if st == nil || st.StageName() != stage {
				continue
			}
			req = r.runOneContext(ctx, pluginID, st, req)
		}
	}
	return req
}

// RunEntryStages 按给定阶段顺序跑一条条目（入库前流水线）。
// 阶段顺序以 plugin.PipelineStages 为准，这里只取其中属于入库期的阶段。
func (r *PipelineRunner) RunEntryStages(ctx context.Context, feed model.Feed, entry model.Entry, stages []string) model.Entry {
	for _, stage := range stages {
		entry = r.RunEntry(ctx, stage, feed, entry)
	}
	return entry
}
