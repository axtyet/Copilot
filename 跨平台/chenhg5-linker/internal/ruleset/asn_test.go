package ruleset

import "testing"

func TestASNPrefixes(t *testing.T) {
	prefixes, err := ASNPrefixes([]byte(`{"version":2,"rules":[{"ip_cidr":["1.1.1.0/24","2606:4700::/32"]}]}`))
	if err != nil || len(prefixes) != 2 {
		t.Fatalf("%v %v", prefixes, err)
	}
	for _, src := range []string{
		`{}`, `{"version":2,"rules":[]}`, `{"version":2,"rules":[{"ip_cidr":["invalid"]}]}`,
		`{"version":2,"rules":[{"domain":["example.com"]}]}`, `{"version":99,"rules":[{"ip_cidr":["1.1.1.0/24"]}]}`,
	} {
		if _, err := ASNPrefixes([]byte(src)); err == nil {
			t.Errorf("accepted invalid ASN data: %s", src)
		}
	}
}
