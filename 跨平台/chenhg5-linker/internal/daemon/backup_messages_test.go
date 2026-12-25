package daemon

import "testing"

func TestBackupMessageCodesAndNames(t *testing.T) {
	messages := backupMessages([]string{"node: named node", "subscription: named subscription", "setting: dns.policy.0", "subscription unavailable: unavailable", "Required subscriptions were read for validation; no cache files are saved until you apply.", "validation with imported content"})
	for i, code := range []string{"node", "subscription", "setting", "subscription_unavailable", "subscription_checked", "validation"} {
		if messages[i].Code != code {
			t.Fatal("unexpected code", messages[i].Code)
		}
	}
	if messages[0].Params["name"] != "named node" || messages[1].Params["name"] != "named subscription" || messages[5].Params != nil {
		t.Fatal("unsafe or lost message parameters")
	}
}
