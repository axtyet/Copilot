package service

import (
	"context"
	"sort"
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
	if r == nil || r.registry == nil || !plugin.ValidPipelineStage(stage) {
		return entry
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
			entry = r.runOne(ctx, pluginID, st, feed, entry)
		}
	}
	return entry
}

// runOne 跑单个插件的单个阶段，超时 / panic / 错误全部隔离到本次调用。
func (r *PipelineRunner) runOne(ctx context.Context, pluginID string, st plugin.PipelineStage, feed model.Feed, entry model.Entry) (updated model.Entry) {
	updated = entry
	stageCtx, cancel := context.WithTimeout(ctx, r.stageTimeout)
	defer cancel()
	defer func() {
		if p := recover(); p != nil {
			logger.Error("plugin pipeline stage panic recovered",
				"module", "service", "action", "pipeline", "stage", st.StageName(),
				"plugin", pluginID, "panic", p)
		}
	}()

	req := plugin.PipelineContext{Stage: st.StageName(), Feed: feed, Entry: entry}
	out, err := st.Process(stageCtx, req)
	if err != nil {
		logger.Warn("plugin pipeline stage failed",
			"module", "service", "action", "pipeline", "stage", st.StageName(),
			"plugin", pluginID, "error", err)
		return updated
	}
	return out.Entry
}

// RunEntryStages 按给定阶段顺序跑一条条目（入库前流水线）。
// 阶段顺序以 plugin.PipelineStages 为准，这里只取其中属于入库期的阶段。
func (r *PipelineRunner) RunEntryStages(ctx context.Context, feed model.Feed, entry model.Entry, stages []string) model.Entry {
	for _, stage := range stages {
		entry = r.RunEntry(ctx, stage, feed, entry)
	}
	return entry
}
