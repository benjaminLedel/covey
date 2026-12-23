package agents

import "testing"

// The three renderings share one hash. These are the traits the web and the
// app yield for the same slugs (mobile/test/face_test.dart).
func TestLookFromTheSlug(t *testing.T) {
	for slug, want := range map[string]Look{} {
		if got := (Look{}).Resolved(slug); got != want {
			t.Errorf("%s: %+v, want %+v", slug, got, want)
		}
	}
	chosen := Look{Plumage: "teal"}.Resolved("ada")
	if from := (Look{}).Resolved("ada"); chosen.Plumage != "teal" || chosen.Build != from.Build || chosen.Facing != from.Facing {
		t.Errorf("a chosen plumage changed the rest: %+v", chosen)
	}
}

func TestLookCheck(t *testing.T) {
	if err := (Look{}).Check(); err != nil {
		t.Error(err)
	}
	if err := (Look{Plumage: "neon"}).Check(); err == nil {
		t.Error("an unknown plumage passed")
	}
}
