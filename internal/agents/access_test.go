package agents

import (
	"reflect"
	"testing"
)

func TestEffectiveAccessHasTheBrowser(t *testing.T) {
	for _, c := range []struct {
		file string
		want []SystemAccess
	}{
		{"", []SystemAccess{{System: "browser"}}},
		{"- system: zammad scope: read", []SystemAccess{{System: "zammad", Scopes: []string{"read"}}, {System: "browser"}}},
		{"- system: browser scope: console", []SystemAccess{{System: "browser", Scopes: []string{"console"}}}},
		{"- system: browser scope: none", nil},
	} {
		if got := EffectiveAccess(c.file); !reflect.DeepEqual(got, c.want) {
			t.Errorf("%q gives %v, not %v", c.file, got, c.want)
		}
	}
}
