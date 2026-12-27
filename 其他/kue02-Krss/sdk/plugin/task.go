package plugin

import (
	"context"
	"encoding/json"
	"errors"
)

// 异步任务（P4-3）：宿主把一个可能耗时的插件工作丢到后台执行，请求线程不被阻塞；
// 前端轮询状态 / 取消 / 读结果。状态机单向迁移：
//
//	queued → running → done
//	                  → failed
//	queued / running → cancelled
//
// 宿主重启后，残留的 queued/running 任务按孤儿任务收口（见后端任务服务的 RecoverOrphans）。

// 任务状态取值。
const (
	TaskQueued    = "queued"
	TaskRunning   = "running"
	TaskDone      = "done"
	TaskFailed    = "failed"
	TaskCancelled = "cancelled"
)

// TerminalTaskState 判断状态是不是终态（done / failed / cancelled）。
func TerminalTaskState(state string) bool {
	switch state {
	case TaskDone, TaskFailed, TaskCancelled:
		return true
	}
	return false
}

// TaskRequest 一次任务执行的入参（宿主 → 插件 handler）。
type TaskRequest struct {
	// Handler 插件注册的任务处理器 ID（同一插件内唯一）。
	Handler string `json:"handler"`
	// Input 不透明输入载荷（JSON，宿主不解释，插件自己解）。
	Input json.RawMessage `json:"input,omitempty"`
}

// TaskResult 任务执行的出参。
type TaskResult struct {
	// Output 不透明结果载荷（JSON）。
	Output json.RawMessage `json:"output,omitempty"`
	// Progress 进度 0..100（可选；running 阶段回填）。
	Progress int `json:"progress,omitempty"`
}

// ErrTaskHandlerNotFound 插件没有注册这个任务处理器。
var ErrTaskHandlerNotFound = errors.New("plugin: 任务处理器不存在")

// TaskHandler 插件注册的一个异步任务处理器。
//
// ctx 由宿主注入超时与取消信号：阻塞等待 / 网络请求都要能随 ctx.Done() 返回，
// 否则宿主仍会被 worker 拖住（与 EntryProcessor 同一条纪律）。
type TaskHandler interface {
	// HandlerID 处理器 ID（插件内唯一，规则 / 前端按它引用）。
	HandlerID() string
	// Run 执行任务；返回结果或错误。
	Run(ctx context.Context, req TaskRequest) (TaskResult, error)
}

// TaskProvider 可选接口：插件提供一组异步任务处理器。
// 内置轨由注册表在 Register 时收集；外部轨由 /meta 上报 handler 清单，宿主适配器同形登记。
type TaskProvider interface {
	TaskHandlers() []TaskHandler
}

// TaskDescriptor 对外（清单 / 前端）描述一个任务处理器，不含可执行本体。
type TaskDescriptor struct {
	PluginID string `json:"pluginId"`
	ID       string `json:"id"`
	Label    string `json:"label"`
	// Description 一句说明这个任务干什么。
	Description string `json:"description,omitempty"`
}
