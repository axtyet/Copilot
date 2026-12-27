package network

import (
	"context"
	"errors"
	"net"
)

// 连接守卫（出网层通用设施）。
//
// 为什么需要：应用层「解析域名 → 判定 IP → 发请求」与真正建连之间隔着一次独立的 DNS 解析，
// 两次解析的结果可以不同（DNS rebinding）：校验时拿到公网记录，拨号时记录已被换成内网地址。
// 只有拨号层知道**实际连上的**是哪个地址，所以复核必须发生在连接建立之后、发出任何字节之前。
//
// 怎么接：调用方把守卫挂到请求 context 上（WithConnGuard），本包所有拨号函数
// （直连腿 / HTTP 代理腿 / SOCKS 代理腿 / 智能档的两条腿）建连成功后都会从 context 取出守卫跑一次。
// 没挂守卫的请求完全不受影响（老行为零变化），所以订阅抓取、AI、代理等既有路径不必改动。
//
// viaProxy：这条连接是拨给**代理主机**的（用户自己配的出网通道），不是拨给目标站的。
// 守卫据此决定要不要复核 —— 本机代理常在 127.0.0.1 / 192.168.x.x，那不是「借代抓摸内网」。
//
// 已知边界：守卫只在新连接建立时跑。长连接复用（keep-alive 命中空闲连接）不会重跑；
// 本包给普通请求用的 transport 都是一次性的（DisableKeepAlives），只有媒体档是长连接。

// ConnGuard 连接建立后的复核钩子：返回 nil = 放行；返回错误 = 关掉这条连接并让本次请求失败。
//
// 参数：ctx 是拨号 context（保留请求 context 的 values）；network / addr 是这次拨号的目标
// （SOCKS 腿上 addr 是目标站地址，conn 连的却是代理主机）；conn 是已建立的连接；
// viaProxy 表示这条连接是拨给代理主机的。
type ConnGuard func(ctx context.Context, network, addr string, conn net.Conn, viaProxy bool) error

// ConnGuardError 连接守卫拒绝：包住守卫返回的错误。
//
// 为什么要单独一个类型：上层要能分清「策略拒绝」和「线路不通」。线路不通可以换一条腿再试
// （智能档先直连后代理）、也可以记进域记忆；策略拒绝不行 —— 换腿等于绕过守卫，把「这个目标
// 解析到了不该碰的地址」悄悄变成一次成功的抓取，还会把结论写进域记忆影响别的请求。
type ConnGuardError struct{ Err error }

func (e *ConnGuardError) Error() string { return e.Err.Error() }

func (e *ConnGuardError) Unwrap() error { return e.Err }

// IsConnGuardRejection 这个错误是不是连接守卫拒绝（穿透 url.Error / net.OpError 等包装）。
func IsConnGuardRejection(err error) bool {
	var rejected *ConnGuardError
	return errors.As(err, &rejected)
}

type connGuardKey struct{}

// WithConnGuard 把连接守卫挂到 context 上；guard 为 nil 时原样返回（等价于没挂守卫）。
func WithConnGuard(ctx context.Context, guard ConnGuard) context.Context {
	if guard == nil {
		return ctx
	}
	return context.WithValue(ctx, connGuardKey{}, guard)
}

// ConnGuardFromContext 取 context 上的连接守卫；没挂返回 nil。
func ConnGuardFromContext(ctx context.Context) ConnGuard {
	if ctx == nil {
		return nil
	}
	guard, _ := ctx.Value(connGuardKey{}).(ConnGuard)
	return guard
}

// guardDialContext 给拨号函数套上连接守卫：建连成功后跑一次守卫，不放行就关掉连接并返回错误。
// 守卫只跑一次且只在建连成功之后 —— 拨号失败照原样返回，不额外包装。
func guardDialContext(dial func(ctx context.Context, network, addr string) (net.Conn, error), viaProxy bool) func(ctx context.Context, network, addr string) (net.Conn, error) {
	return func(ctx context.Context, network, addr string) (net.Conn, error) {
		conn, err := dial(ctx, network, addr)
		if err != nil {
			return nil, err
		}
		guard := ConnGuardFromContext(ctx)
		if guard == nil {
			return conn, nil
		}
		if err := guard(ctx, network, addr, conn, viaProxy); err != nil {
			_ = conn.Close()
			return nil, &ConnGuardError{Err: err}
		}
		return conn, nil
	}
}
