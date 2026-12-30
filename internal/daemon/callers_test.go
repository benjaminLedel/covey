package daemon

import "testing"

func TestJudgeCallers(t *testing.T) {
	const self, outer, sub = 100, 200, 300
	c := &callers{}
	c.outerStarted(outer)
	started, done := c.subRun()

	// The sub-run's process is not known yet: a direct child could be it.
	if c.judge([]int{sub, self, 1}, self) == nil {
		t.Error("a child of the daemon passed while a sub-run was starting")
	}
	started(sub)
	done()

	for name, tc := range map[string]struct {
		chain []int
		self  int
		ok    bool
	}{
		"outer run":                    {[]int{outer, self, 1}, self, true},
		"shell of the outer run":       {[]int{201, 202, outer, self, 1}, self, true},
		"daemon itself":                {[]int{self, 1}, self, true},
		"shell of a plugin":            {[]int{400, self, 1}, self, true},
		"sub-run":                      {[]int{sub, self, 1}, self, false},
		"shell of the sub-run":         {[]int{301, 302, sub, self, 1}, self, false},
		"orphan":                       {[]int{303, 1}, self, false},
		"nobody":                       {nil, self, false},
		"daemon as PID 1: outer run":   {[]int{outer, 1}, 1, true},
		"daemon as PID 1: itself":      {[]int{1}, 1, true},
		"daemon as PID 1: orphan":      {[]int{303, 1}, 1, false},
		"daemon as PID 1: the sub-run": {[]int{sub, 1}, 1, false},
	} {
		if err := c.judge(tc.chain, tc.self); (err == nil) != tc.ok {
			t.Errorf("%s: %v", name, err)
		}
	}
}
