package service

import (
	"context"
	"encoding/json"
	"sync"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/pkg/logger"
)

// 宿主事件总线（entry.created / refresh.done / filter.matched）。
//
// 纪律与流水线 / 任务一致：
//   - 异步投递：主流程只入队，不等插件处理；
//   - 单事件超时、panic 恢复、错误隔离记日志，不影响其他插件；
//   - 有界队列，满则丢弃并记日志；
//   - 未启用 / 未订阅的插件不投递；
//   - 事件载荷只含公开安全字段，不含凭证 / 密钥。

// defaultEventTimeout 单个插件处理一次事件的时限。
const defaultEventTimeout = 5 * time.Second

// defaultEventQueue 队列容量（条目入库批量场景下削峰用）。
const defaultEventQueue = 256

// PluginEventPublisher 事件投递接口（触发点只依赖这一侧）。
type PluginEventPublisher interface {
	Publish(eventName string, payload any)
	// Active 是否装配了真实总线；未装配时空实现返回 false，触发点可据此跳过额外取数。
	Active() bool
}

type queuedEvent struct {
	Name    string
	Payload any
	At      time.Time
}

type eventBus struct {
	registry *plugin.Registry
	timeout  time.Duration
	queue    chan queuedEvent
	closed   chan struct{}
	wg       sync.WaitGroup
}

// NewPluginEventBus 造事件总线；registry 为 nil 时退化为不投递（零回归）。
func NewPluginEventBus(registry *plugin.Registry, opts ...EventBusOption) *eventBus {
	b := &eventBus{
		registry: registry,
		timeout:  defaultEventTimeout,
		queue:    make(chan queuedEvent, defaultEventQueue),
		closed:   make(chan struct{}),
	}
	for _, o := range opts {
		o(b)
	}
	return b
}

// EventBusOption 总线可调参数。
type EventBusOption func(b *eventBus)

// WithEventTimeout 覆盖单事件处理时限。
func WithEventTimeout(d time.Duration) EventBusOption {
	return func(b *eventBus) { b.timeout = d }
}

// WithEventQueueSize 覆盖队列容量。
func WithEventQueueSize(n int) EventBusOption {
	return func(b *eventBus) {
		if n > 0 {
			b.queue = make(chan queuedEvent, n)
		}
	}
}

// Start 启动后台投递 worker。
func (b *eventBus) Start() {
	if b == nil {
		return
	}
	b.wg.Add(1)
	go b.run()
}

// Close 停 worker 并等已入队事件派发完（不阻塞主流程的关闭路径）。
func (b *eventBus) Close() {
	if b == nil {
		return
	}
	close(b.closed)
	b.wg.Wait()
}

func (b *eventBus) run() {
	defer b.wg.Done()
	for {
		select {
		case <-b.closed:
			return
		case ev := <-b.queue:
			b.dispatch(ev)
		}
	}
}

// Active 是否装配了真实总线（registry 非空）。
func (b *eventBus) Active() bool {
	return b != nil && b.registry != nil
}

// Publish 入队一次事件；队列满则丢弃并记日志，不阻塞调用方。
func (b *eventBus) Publish(eventName string, payload any) {
	if b == nil || b.registry == nil || !plugin.ValidEvent(eventName) {
		return
	}
	ev := queuedEvent{Name: eventName, Payload: payload, At: time.Now()}
	select {
	case b.queue <- ev:
	default:
		logger.Warn("event bus queue full, event dropped",
			"module", "service", "action", "event", "event", eventName)
	}
}

// dispatch 把事件投给所有订阅插件；每个插件独立 goroutine，超时 / panic 隔离。
func (b *eventBus) dispatch(ev queuedEvent) {
	pluginIDs := b.registry.SubscribedPlugins(ev.Name)
	if len(pluginIDs) == 0 {
		return
	}
	raw, _ := json.Marshal(ev.Payload)
	for _, id := range pluginIDs {
		handler, ok := b.registry.LookupEventHandler(id)
		if !ok {
			continue
		}
		b.wg.Add(1)
		go func(pluginID string, h plugin.EventHandler) {
			defer b.wg.Done()
			defer func() {
				if p := recover(); p != nil {
					logger.Error("plugin event panic recovered",
						"module", "service", "action", "event", "event", ev.Name, "plugin", pluginID, "panic", p)
				}
			}()
			ctx, cancel := context.WithTimeout(context.Background(), b.timeout)
			defer cancel()
			event := plugin.Event{
				Name:       ev.Name,
				PluginID:   pluginID,
				Payload:    raw,
				OccurredAt: ev.At,
			}
			if err := h.HandleEvent(ctx, event); err != nil {
				logger.Warn("plugin event handler failed",
					"module", "service", "action", "event", "event", ev.Name, "plugin", pluginID, "error", err)
			}
		}(id, handler)
	}
}

// ---- 包级装配（main.go 启动时调一次；未装配时 getter 返回不投递的空总线）----

var (
	eventBusMu sync.RWMutex
	eventBusFn PluginEventPublisher
)

// SetPluginEventBus 装配宿主事件总线（main.go 调用；传 nil 复位）。
func SetPluginEventBus(fn PluginEventPublisher) {
	eventBusMu.Lock()
	eventBusFn = fn
	eventBusMu.Unlock()
}

// PluginEventBusFn 取当前装配的事件总线；未装配返回空实现（调用方零回归）。
func PluginEventBusFn() PluginEventPublisher {
	eventBusMu.RLock()
	fn := eventBusFn
	eventBusMu.RUnlock()
	if fn == nil {
		return nopEventBus{}
	}
	return fn
}

type nopEventBus struct{}

func (nopEventBus) Publish(string, any) {}

func (nopEventBus) Active() bool { return false }
