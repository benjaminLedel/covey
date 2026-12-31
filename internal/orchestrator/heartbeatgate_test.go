package orchestrator

import "testing"

func TestListsSomething(t *testing.T) {
	for _, c := range []struct {
		body string
		want bool
	}{
		{"", false},
		{"# Waiting for the customer\n\nChecked by the heartbeat, see [[project-acme]].\n", false},
		{"# Waiting\n\n- #12 asked on Monday\n", true},
		{"1. #12\n", true},
		{"- [x] #12 answered\n", false},
		{"- [x] #12 answered\n- [ ] #13\n", true},
		{"| Issue | Since |\n|---|---|\n", false},
		{"| Issue | Since |\n|---|---|\n| #12 | Monday |\n", true},
		{"---\n\nnothing at the moment\n", false},
	} {
		if got := listsSomething(c.body); got != c.want {
			t.Errorf("listsSomething(%q) = %v, want %v", c.body, got, c.want)
		}
	}
}
