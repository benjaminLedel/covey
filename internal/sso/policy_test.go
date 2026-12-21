package sso

import (
	"encoding/json"
	"strings"
	"testing"
)

const samplePolicy = `{"issuer":"https://id.example.org","client_id":"test","domains":["example.org","example.net"],"groups":["/read","/write","/lead"],"local_only":["support@example.org"]}`

func TestLoginPolicy(t *testing.T) {
	p, err := ParseLoginPolicy(samplePolicy)
	if err != nil {
		t.Fatal(err)
	}
	yes, no := true, false
	for _, domain := range p.Domains {
		for _, group := range p.Groups {
			raw, _ := json.Marshal([]string{"/other", group})
			if _, err := p.loginRole(claims{Email: "Test@" + domain, EmailVerified: &yes, Groups: raw}, false); err != nil {
				t.Fatal(domain, group)
			}
		}
	}
	for _, test := range []struct {
		email    string
		verified *bool
		groups   string
	}{
		{"user@example.org", nil, `["/read"]`},
		{"user@example.org", &no, `["/read"]`},
		{"", &yes, `["/read"]`},
		{"user@sub.example.net", &yes, `["/read"]`},
		{"user@example.net.evil", &yes, `["/read"]`},
		{"SuPport@example.org", &yes, `["/read"]`},
		{"user@example.org", &yes, `["/other/read"]`},
		{"user@example.org", &yes, `"/read"`},
		{"user@example.org", &yes, `[]`},
		{"user@example.org", &yes, `null`},
		{"user@example.org", &yes, ""},
	} {
		if _, err := p.loginRole(claims{PreferredUsername: "user@example.org", Email: test.email, EmailVerified: test.verified, Groups: json.RawMessage(test.groups)}, true); err == nil {
			t.Errorf("accepted %+v", test)
		}
	}
	if p.accountAllowed("a", "a", true) || p.accountAllowed("b", "a", false) || !p.accountAllowed("A", "a", false) {
		t.Fatal("account guard")
	}
	if p.provider(Config{Issuer: p.Issuer, ClientID: p.ClientID}) != nil || p.provider(Config{Issuer: p.Issuer, ClientID: "wrong"}) == nil || p.provider(Config{Issuer: "https://other.example.org", ClientID: p.ClientID}) == nil {
		t.Fatal("provider guard")
	}
}
func TestLoginPolicyConfiguration(t *testing.T) {
	for _, raw := range []string{"null", "{}", samplePolicy + "{}", strings.Replace(samplePolicy, "groups", "group", 1), strings.Replace(samplePolicy, "/lead", "*", 1), strings.Replace(samplePolicy, "https:", "http:", 1)} {
		if _, err := ParseLoginPolicy(raw); err == nil {
			t.Error("accepted invalid policy")
		}
	}
	p, err := ParseLoginPolicy("")
	role, roleErr := p.loginRole(claims{}, true)
	if err != nil || p != nil || role != "" || roleErr != nil || p.provider(Config{}) != nil || !p.accountAllowed("a", "b", true) {
		t.Fatal("default changed")
	}
}

func TestManagedSeatRoles(t *testing.T) {
	policy := func(groups string) (*LoginPolicy, error) {
		return ParseLoginPolicy(strings.TrimSuffix(samplePolicy, "}") + `,"org_admin_groups":` + groups + "}")
	}
	for _, bad := range []string{`[]`, `["/unknown"]`, `["*"]`} {
		if _, err := policy(bad); err == nil {
			t.Fatalf("accepted %s", bad)
		}
	}
	p, err := policy(`["/lead"]`)
	if err != nil {
		t.Fatal(err)
	}
	yes := true
	c := claims{Email: "user@example.org", EmailVerified: &yes}
	for _, tc := range []struct {
		groups, role string
		ok           bool
	}{
		{`["/read","/lead"]`, "org_admin", true},
		{`["/lead","/write"]`, "org_admin", true},
		{`["/read","/other/lead"]`, "auditor", true},
		{`["/other/lead"]`, "", false},
		{`["/lead",42]`, "", false},
	} {
		c.Groups = json.RawMessage(tc.groups)
		if got, err := p.loginRole(c, true); got != tc.role || (err == nil) != tc.ok {
			t.Fatal(tc.groups, got, err)
		}
		if _, err := p.loginRole(c, false); err == nil {
			t.Fatal("optional SSO accepted")
		}
	}
}

func TestGroupValuesAreOpaque(t *testing.T) {
	p, err := ParseLoginPolicy(`{"issuer":"https://login.example.org","client_id":"web","domains":["example.org"],"groups":["Staff","d2adcb4d-4473-4186-8064-a289d8068257"],"org_admin_groups":["d2adcb4d-4473-4186-8064-a289d8068257"]}`)
	if err != nil {
		t.Fatal(err)
	}
	yes := true
	for groups, want := range map[string]string{
		`["Staff"]`: "auditor",
		`["Staff","d2adcb4d-4473-4186-8064-a289d8068257"]`: "org_admin",
		`["staff"]`:  "",
		`["/Staff"]`: "",
	} {
		got, err := p.loginRole(claims{Email: "user@example.org", EmailVerified: &yes, Groups: json.RawMessage(groups)}, true)
		if got != want || (err != nil) != (want == "") {
			t.Fatal(groups, got, err)
		}
	}
}
