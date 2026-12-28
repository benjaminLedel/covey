package details

import (
	"slices"
	"testing"
)

func TestClean(t *testing.T) {
	d, err := Clean(map[string]string{"first_name": " Ada ", "city": "", "birth_date": "1990-12-10"})
	if err != nil || d["first_name"] != "Ada" || len(d) != 2 {
		t.Fatalf("%v, %v", d, err)
	}
	for _, bad := range []map[string]string{
		{"password": "x"}, {"birth_date": "10.12.1990"}, {"email": "ada"}, {"email": "ada@"}, {"street": "a\nb"},
	} {
		if d, err := Clean(bad); err == nil {
			t.Errorf("%v taken as %v", bad, d)
		}
	}
}

func TestWish(t *testing.T) {
	w, err := NewWish("shop.example.org:8443", []string{"city", "first_name", "nonsense"})
	if err != nil || !slices.Equal(w.Fields, []string{"first_name", "city"}) {
		t.Fatalf("%+v, %v", w, err)
	}
	if back, ok := ParseWish(Wait + w.String()); !ok || back.String() != w.String() {
		t.Errorf("read back as %+v", back)
	}
	for _, bad := range []string{"", "shop.example.org", "shop.example.org/", "shop.example.org/password", "a b/city"} {
		if w, ok := ParseWish(bad); ok {
			t.Errorf("%q read as %+v", bad, w)
		}
	}
}
