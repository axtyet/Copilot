package daemon

import (
	"os"
	"slices"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/profile"
)

const ownConf = `
proxies:
  - {name: HK, type: ss, server: 192.0.2.1, port: 8388, cipher: aes-128-gcm, password: p}
  - {name: JP, type: ss, server: 192.0.2.2, port: 8388, cipher: aes-128-gcm, password: p}
proxy-groups:
  - {name: Main, type: select, proxies: [HK, JP]}
  - {name: Video, type: select, proxies: [JP, Main]}
rules:
  - DOMAIN-SUFFIX,video.example,Video
  - DOMAIN-SUFFIX,old.example,Main
  - MATCH,Main
`

// ownConf2 is the provider's next version: other group names, a rule less
// and one more.
const ownConf2 = `
proxies:
  - {name: HK, type: ss, server: 192.0.2.1, port: 8388, cipher: aes-128-gcm, password: p}
proxy-groups:
  - {name: Proxies, type: select, proxies: [HK]}
rules:
  - SRC-IP-CIDR,192.0.2.77/32,DIRECT
  - DOMAIN-SUFFIX,new.example,Proxies
  - MATCH,Proxies
`

func importOwn(t *testing.T, s *Service, conf string, keep *bool, dry bool) api.ClashImportResult {
	t.Helper()
	res, err := s.ImportClash(api.ClashImport{YAML: conf, KeepRules: keep, DryRun: dry})
	if err != nil {
		t.Fatal(err)
	}
	return res
}

func addRule(t *testing.T, s *Service, rule string) {
	t.Helper()
	if _, err := s.AddRule(api.RuleAdd{Rule: rule}); err != nil {
		t.Fatal(err)
	}
}

func ownNow(s *Service) (own []string) {
	for _, r := range s.Rules().Rules {
		if r.Own {
			own = append(own, r.Line)
		}
	}
	return own
}

func wantRules(t *testing.T, what string, got []string, want ...string) {
	t.Helper()
	if !slices.Equal(got, want) {
		t.Errorf("%s:\n got %s\nwant %s", what, strings.Join(got, "\n     "), strings.Join(want, "\n     "))
	}
}

func TestImportKeepsOwnRules(t *testing.T) {
	s, _ := newBackupService(t)
	s.setImportedRules(&importedRules{Rules: map[string]int{}})
	importOwn(t, s, ownConf, nil, false)
	if own := ownNow(s); own != nil {
		t.Fatalf("imported rules are taken for the person's: %v", own)
	}
	addRule(t, s, "DOMAIN-SUFFIX,intranet.example,DIRECT")
	addRule(t, s, "DOMAIN-SUFFIX,follow.example,Main")
	addRule(t, s, "SRC-IP-CIDR,192.0.2.50/32,DIRECT")
	mine := []string{"SRC-IP-CIDR,192.0.2.50/32,DIRECT", "DOMAIN-SUFFIX,follow.example,Main", "DOMAIN-SUFFIX,intranet.example,DIRECT"}
	wantRules(t, "own", ownNow(s), mine...)

	// The same configuration again: nothing of theirs is lost.
	before := slices.Clone(s.prof.Rules)
	res := importOwn(t, s, ownConf, nil, false)
	wantRules(t, "rules after the same import", s.prof.Rules, before...)
	wantRules(t, "own after the same import", ownNow(s), mine...)
	if !res.OwnRulesKnown || !res.OwnRulesKept || len(res.OwnRules) != 3 || res.Rules != 3 {
		t.Errorf("result: known %v kept %v own %v rules %d", res.OwnRulesKnown, res.OwnRulesKept, res.OwnRules, res.Rules)
	}

	// The next version: the main group has another name, and the rule
	// follows it. Device rules stay first.
	pre := importOwn(t, s, ownConf2, nil, true)
	res = importOwn(t, s, ownConf2, nil, false)
	if !slices.Equal(pre.OwnRules, res.OwnRules) || res.OwnRules[1].Becomes != "DOMAIN-SUFFIX,follow.example,Proxies" {
		t.Errorf("own rules: preview %+v, import %+v", pre.OwnRules, res.OwnRules)
	}
	wantRules(t, "rules after the next version", s.prof.Rules,
		"SRC-IP-CIDR,192.0.2.50/32,DIRECT", "SRC-IP-CIDR,192.0.2.77/32,DIRECT",
		"DOMAIN-SUFFIX,follow.example,Proxies", "DOMAIN-SUFFIX,intranet.example,DIRECT",
		"DOMAIN-SUFFIX,new.example,Proxies", "MATCH,Proxies")
	if own := ownNow(s); len(own) != 3 {
		t.Errorf("own after the next version: %v", own)
	}

	// Told not to, it replaces them as before.
	no := false
	res = importOwn(t, s, ownConf, &no, false)
	if res.OwnRulesKept || len(res.OwnRules) != 3 || len(s.prof.Rules) != 3 {
		t.Errorf("keep_rules false: kept %v, own %d, rules %v", res.OwnRulesKept, len(res.OwnRules), s.prof.Rules)
	}
}

func TestImportOwnRulesUnknown(t *testing.T) {
	s, _ := newBackupService(t)
	s.setImportedRules(nil) // a profile from before Linker kept a record
	if _, err := s.ChangeProfileWithBackup(sum(api.SumProfileReplaced, "setup"), false, func(p *profile.Profile) error {
		p.Rules = append([]string{"DOMAIN-SUFFIX,mine.example,DIRECT", "DOMAIN-SUFFIX,new.example,DIRECT"}, p.Rules...)
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	pre := importOwn(t, s, ownConf2, nil, true)
	if pre.OwnRulesKnown || pre.OwnRulesKept || len(pre.OwnRules) < 2 || pre.OwnRules[0].Rule != "DOMAIN-SUFFIX,mine.example,DIRECT" {
		t.Fatalf("preview: known %v kept %v own %+v", pre.OwnRulesKnown, pre.OwnRulesKept, pre.OwnRules)
	}
	if s.imported != nil {
		t.Error("a preview left a record")
	}
	yes := true
	importOwn(t, s, ownConf2, &yes, false)
	if !slices.Contains(s.prof.Rules, "DOMAIN-SUFFIX,mine.example,DIRECT") || !slices.Contains(ownNow(s), "DOMAIN-SUFFIX,mine.example,DIRECT") {
		t.Errorf("asked to keep them: rules %v, own %v", s.prof.Rules, ownNow(s))
	}
}

func TestOwnRulesBringWhatTheyName(t *testing.T) {
	s, _ := newBackupService(t)
	s.setImportedRules(&importedRules{Rules: map[string]int{}})
	importOwn(t, s, ownConf, nil, false)
	if _, err := s.ChangeProfileWithBackup(sum(api.SumProfileReplaced, "setup"), false, func(p *profile.Profile) error {
		p.Groups = append(p.Groups, profile.Group{Name: "Work", Type: profile.GroupSelect, Proxies: []string{"JP", "Main", "Mine inside", "HK"}},
			profile.Group{Name: "Mine inside", Type: profile.GroupSelect, Proxies: []string{"HK"}},
			profile.Group{Name: "Stray", Type: profile.GroupSelect, Proxies: []string{"HK"}},
			profile.Group{Name: "Only JP", Type: profile.GroupSelect, Proxies: []string{"JP", "DIRECT"}})
		p.RuleSets = append(p.RuleSets, profile.RuleSet{Name: "Mine", URL: "https://example.com/mine.list", Format: profile.RuleSetList})
		p.SubRules = map[string][]string{"office": {"DOMAIN-SUFFIX,office.example,Work", "MATCH,DIRECT"},
			"broken": {"DOMAIN-SUFFIX,stray.example,Stray", "MATCH,JP"}}
		p.Rules = append([]string{
			"DOMAIN-SUFFIX,work.example,Work",
			"DOMAIN-SUFFIX,jp.example,Only JP",
			"DOMAIN-SUFFIX,line.example,JP",
			"RULE-SET,Mine,DIRECT",
			"SUB-RULE,(NETWORK,udp),office",
			"SUB-RULE,(NETWORK,tcp),broken",
		}, p.Rules...)
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := s.RouteSite(api.SiteRouteRequest{Domain: "us.example", Via: "US"}); err != nil {
		t.Fatal(err)
	}
	res := importOwn(t, s, ownConf2, nil, false)
	lost := map[string]string{}
	for _, o := range res.OwnRules {
		if o.Problem != "" {
			lost[o.Rule] = o.Problem
		}
	}
	// JP is not in the new version: neither the rule to it nor a group of
	// nothing else can stay.
	if len(res.OwnRules) != 7 || len(lost) != 3 || lost["DOMAIN-SUFFIX,line.example,JP"] == "" || lost["DOMAIN-SUFFIX,jp.example,Only JP"] == "" {
		t.Errorf("own rules: %+v", res.OwnRules)
	}
	for _, line := range []string{"DOMAIN-SUFFIX,work.example,Work", "RULE-SET,Mine,DIRECT", "SUB-RULE,(NETWORK,udp),office"} {
		if !slices.Contains(s.prof.Rules, line) {
			t.Errorf("%s is gone: %v", line, s.prof.Rules)
		}
	}
	i := slices.IndexFunc(s.prof.Groups, func(g profile.Group) bool { return g.Name == "Work" })
	if i < 0 || !slices.Equal(s.prof.Groups[i].Proxies, []string{"Proxies", "Mine inside", "HK"}) {
		t.Errorf("groups: %+v", s.prof.Groups)
	}
	if slices.ContainsFunc(s.prof.Groups, func(g profile.Group) bool { return g.Name == "Stray" }) || s.prof.SubRules["broken"] != nil {
		t.Error("what only a rule that is not kept names came along")
	}
	if !slices.ContainsFunc(s.prof.Groups, func(g profile.Group) bool { return g.Country == "US" }) {
		t.Error("the country a site was sent to is gone")
	}
	if mainGroupOf(s.prof) != "Proxies" {
		t.Errorf("main group %q", mainGroupOf(s.prof))
	}
}

func TestOwnRulesFollowChanges(t *testing.T) {
	s, _ := newBackupService(t)
	s.setImportedRules(&importedRules{Rules: map[string]int{}})
	importOwn(t, s, ownConf, nil, false)

	// Renaming a group rewrites imported rules: they stay the import's.
	films := s.prof.Groups[slices.IndexFunc(s.prof.Groups, func(g profile.Group) bool { return g.Name == "Video" })]
	films.Name = "Films"
	if _, err := s.SetGroup(api.GroupSet{Group: films, OldName: "Video"}); err != nil {
		t.Fatal(err)
	}
	if own := ownNow(s); own != nil {
		t.Errorf("after renaming a group: own %v", own)
	}
	// An imported rule the person edits becomes theirs.
	i := slices.Index(s.prof.Rules, "DOMAIN-SUFFIX,old.example,Main")
	if _, err := s.UpdateRule(api.RuleUpdate{Index: i, Rule: "DOMAIN-SUFFIX,old.example,DIRECT"}); err != nil {
		t.Fatal(err)
	}
	wantRules(t, "own after an edit", ownNow(s), "DOMAIN-SUFFIX,old.example,DIRECT")
	// So does one they remove and add again.
	if _, err := s.RemoveRule(api.RuleRemove{Rule: "DOMAIN-SUFFIX,video.example,Films"}); err != nil {
		t.Fatal(err)
	}
	addRule(t, s, "DOMAIN-SUFFIX,video.example,Films")
	if own := ownNow(s); len(own) != 2 {
		t.Errorf("own after removing and adding: %v", own)
	}

	// A restart keeps the record; undoing an import tells rules apart still.
	s.imported = nil
	s.loadImportedRules()
	if own := ownNow(s); len(own) != 2 {
		t.Errorf("own after a restart: %v", own)
	}
	if fi, err := os.Stat(s.importedRulesPath()); err != nil || fi.Size() == 0 {
		t.Fatalf("record: %v", err)
	}
	rules := slices.Clone(s.prof.Rules)
	res := importOwn(t, s, ownConf2, nil, false)
	v, err := s.PreviewRestore(api.RestorePreviewRequest{BackupID: res.BackupID})
	if err != nil || !v.CanApply {
		t.Fatalf("preview: %v %+v", err, v.Issues)
	}
	if _, err := s.RestoreBackup(api.RestoreRequest{PreviewID: v.PreviewID}); err != nil {
		t.Fatal(err)
	}
	wantRules(t, "rules after undo", s.prof.Rules, rules...)
	if own := ownNow(s); len(own) != 2 {
		t.Errorf("own after undo: %v", own)
	}
}

func TestSurgeImportKeepsOwnRules(t *testing.T) {
	const conf = "[Proxy]\nHK = trojan, 192.0.2.1, 443, password=p\n[Proxy Group]\nMain = select, HK\n[Rule]\nDOMAIN-SUFFIX,a.example,Main\nFINAL,Main\n"
	s, _ := newBackupService(t)
	s.setImportedRules(&importedRules{Rules: map[string]int{}})
	for range 2 {
		res, err := s.ImportSurge(api.SurgeImport{Conf: conf})
		if err != nil {
			t.Fatal(err)
		}
		if res.Rules != 2 {
			t.Errorf("rules %d", res.Rules)
		}
		if !slices.Contains(s.prof.Rules, "DOMAIN-SUFFIX,mine.example,DIRECT") {
			addRule(t, s, "DOMAIN-SUFFIX,mine.example,DIRECT")
		}
		wantRules(t, "own", ownNow(s), "DOMAIN-SUFFIX,mine.example,DIRECT")
	}
}

// The config carries a line of the subscription under the name the person's
// rule uses: the rule follows to the subscription's line, and stays theirs.
func TestOwnRulesFollowFoldedLines(t *testing.T) {
	s := dupService(t)
	s.setImportedRules(&importedRules{Rules: map[string]int{}})
	if _, err := s.ImportNodes(api.ImportRequest{Text: "proxies:\n" + trojanLine("Own", 20443, "mine")}); err != nil {
		t.Fatal(err)
	}
	addRule(t, s, "DOMAIN-SUFFIX,mine.example,Own")
	conf := strings.Replace(providerYAML(dupLines...), "proxy-groups:", strings.TrimSuffix(trojanLine("Own", 10443, "fixture"), "\n")+"\nproxy-groups:", 1)
	importOwn(t, s, conf, nil, false)
	i := slices.IndexFunc(s.prof.Rules, func(l string) bool { return strings.Contains(l, "mine.example") })
	if i < 0 || strings.HasSuffix(s.prof.Rules[i], ",Own") {
		t.Fatalf("rules: %v", s.prof.Rules)
	}
	if !slices.Contains(ownNow(s), s.prof.Rules[i]) {
		t.Errorf("%s is not the person's any more: %v", s.prof.Rules[i], ownNow(s))
	}
}
