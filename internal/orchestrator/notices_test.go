package orchestrator

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func events(t *testing.T, raw string) []calendarEvent {
	t.Helper()
	var out []calendarEvent
	if err := json.Unmarshal([]byte(raw), &out); err != nil {
		t.Fatal(err)
	}
	return out
}

// Both providers' events are read; two at once are named at the later one, and a changed
// one is new again while an unchanged one is not.
func TestCalendarItems(t *testing.T) {
	google := `[{"id":"a_20300305","summary":"Dentist","start":{"dateTime":"2030-03-05T09:00:00+01:00"},"end":{"dateTime":"2030-03-05T10:00:00+01:00"}},
		{"id":"b","summary":"Review","start":{"dateTime":"2030-03-05T09:30:00+01:00"},"end":{"dateTime":"2030-03-05T11:00:00+01:00"}},
		{"id":"c","summary":"Holiday","start":{"date":"2030-03-05"},"end":{"date":"2030-03-06"}},
		{"id":"d","summary":"Party","start":{"dateTime":"2030-03-05T09:00:00+01:00"},"end":{"dateTime":"2030-03-05T10:00:00+01:00"},"attendees":[{"self":true,"responseStatus":"declined"}]}]`
	first := calendarItems("google", events(t, google))
	if len(first) != 3 {
		t.Fatalf("%d items", len(first))
	}
	if !strings.Contains(first[0].Text, `"at_the_same_time":null`) || !strings.Contains(first[1].Text, `"at_the_same_time":["Dentist"]`) || !strings.Contains(first[2].Text, `"at_the_same_time":null`) || first[0].Matter != "google:event:a" {
		t.Errorf("%+v", first)
	}
	again := calendarItems("google", events(t, strings.ReplaceAll(google, "Party", "Feast")))
	moved := calendarItems("google", events(t, strings.Replace(google, "T11:00", "T12:00", 1)))
	if again[1].Ref != first[1].Ref || moved[1].Ref == first[1].Ref || moved[1].Matter != first[1].Matter || moved[2].Ref != first[2].Ref {
		t.Errorf("refs: %s, %s, %s", first[1].Ref, again[1].Ref, moved[1].Ref)
	}
	microsoft := calendarItems("microsoft", events(t, `[{"id":"x","subject":"One","start":{"dateTime":"2030-03-05T09:00:00.0000000","timeZone":"Europe/Berlin"},"end":{"dateTime":"2030-03-05T10:00:00.0000000","timeZone":"Europe/Berlin"},"responseStatus":{"response":"accepted"}},
		{"id":"y","subject":"Two","start":{"dateTime":"2030-03-05T08:30:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2030-03-05T09:30:00.0000000","timeZone":"UTC"}},
		{"id":"z","subject":"Off","isCancelled":true,"start":{"dateTime":"2030-03-05T08:30:00.0000000","timeZone":"UTC"},"end":{"dateTime":"2030-03-05T09:30:00.0000000","timeZone":"UTC"}}]`))
	if len(microsoft) != 3 || !strings.Contains(microsoft[1].Text, `["One"]`) || !strings.Contains(microsoft[2].Text, `"cancelled":true`) {
		t.Errorf("%+v", microsoft)
	}
}

func TestMailTime(t *testing.T) {
	want := time.Date(2030, 3, 5, 8, 0, 0, 0, time.UTC)
	for _, s := range []string{"2030-03-05T08:00:00Z", "Tue, 5 Mar 2030 09:00:00 +0100"} {
		if got, err := mailTime(s); err != nil || !got.Equal(want) {
			t.Errorf("%s: %s, %v", s, got, err)
		}
	}
}
