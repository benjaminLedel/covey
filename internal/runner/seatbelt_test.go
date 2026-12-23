package runner

import (
	"strings"
	"testing"
)

func TestSeatbeltProfileNamesOnlyWhatIsGiven(t *testing.T) {
	got, err := seatbeltProfile(seatbeltPaths{Home: "/h/a", Temp: "/t", Programs: []string{"/p"},
		Shares: []Share{{Name: "r", Path: `/s/the "old" one`, ReadOnly: true}, {Name: "w", Path: "/s/w"}}})
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		"(deny default)",
		`(allow file-read* file-write* (subpath "/h/a"))`,
		`(allow file-read* (subpath "/p"))`,
		`(allow file-read* (subpath "/s/the \"old\" one"))`,
		`(allow file-read* file-write* (subpath "/s/w"))`,
	} {
		if !strings.Contains(got, want) {
			t.Errorf("missing: %s", want)
		}
	}
	for _, not := range []string{`"/Users"`, "allow default", "lsopen", "appleevent"} {
		if strings.Contains(got, not) {
			t.Errorf("the profile carries %s", not)
		}
	}
	for _, bad := range []string{"", "/", "relative", "/a\nb"} {
		if _, err := seatbeltProfile(seatbeltPaths{Home: bad, Temp: "/t"}); err == nil {
			t.Errorf("home %q was taken", bad)
		}
	}
}
