package remote

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"

	"github.com/chenhg5/linker/internal/core"
)

var _ core.KillSwitch = (*Client)(nil)

// KillSwitch asks the Helper where its kill switch stands.
func (c *Client) KillSwitch(ctx context.Context) (core.KillSwitchState, error) {
	return c.killSwitch(ctx, http.MethodGet, nil)
}

// SetKillSwitch arms (on) or lifts the Helper's kill switch.
func (c *Client) SetKillSwitch(ctx context.Context, on bool) (core.KillSwitchState, error) {
	return c.killSwitch(ctx, http.MethodPost, fmt.Appendf(nil, `{"on":%t}`, on))
}

func (c *Client) killSwitch(ctx context.Context, method string, body []byte) (core.KillSwitchState, error) {
	var st core.KillSwitchState
	r, err := http.NewRequestWithContext(ctx, method, "http://helper/kill-switch", bytes.NewReader(body))
	if err != nil {
		return st, err
	}
	resp, err := c.hc.Do(r)
	if err != nil {
		return st, err
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusOK:
		return st, json.NewDecoder(io.LimitReader(resp.Body, 4096)).Decode(&st)
	case http.StatusNotFound, http.StatusMethodNotAllowed:
		return st, core.ErrKillSwitchHelperTooOld
	}
	b, _ := io.ReadAll(io.LimitReader(resp.Body, 2048))
	msg := strings.TrimSpace(string(b))
	if resp.StatusCode == http.StatusNotImplemented {
		return st, fmt.Errorf("%w: %s", core.ErrKillSwitchUnsupported, msg)
	}
	return st, fmt.Errorf("kill switch: HTTP %d: %s", resp.StatusCode, msg)
}
