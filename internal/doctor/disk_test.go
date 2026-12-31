package doctor

import "testing"

func TestLevelOf(t *testing.T) {
	const gb = int64(1) << 30
	for _, c := range []struct {
		total, free int64
		want        DiskLevel
	}{
		{0, 0, DiskFine}, // no figure
		{250 * gb, 60 * gb, DiskFine},
		{250 * gb, 20 * gb, DiskLow},
		{250 * gb, 8 * gb, DiskCritical},
		{8000 * gb, 400 * gb, DiskFine}, // a small share of a large disk
		{40 * gb, 10 * gb, DiskFine},    // a small disk with a quarter free
	} {
		if got := LevelOf(c.total, c.free); got != c.want {
			t.Errorf("%d of %d GB free: %v, want %v", c.free/gb, c.total/gb, got, c.want)
		}
	}
}
