package backlog

import "testing"

// The same issue under another wording is the same work; a different issue,
// or the same number in another project, is not.
func TestSameWork(t *testing.T) {
	same := [][2]string{
		{"educa/educa #865: Deploy-CI ohne Migrationsschritt", "educa/educa #865: Kein Migrationsschritt in den fuu-Deploy-Jobs"},
		{"educa/educa #866: Sicherheit – Zugangsdaten im Klartext", "educa #866: Zugangsdaten im Klartext in der CI-Konfiguration"},
		{"educa #888: Bereichsbild", "educa/educa#888: Bereichsbild hochladen"},
		{"Zurück an den Kunden · gitlab:issue13!1319", "issue13!1319 nachfassen"},
		{"Release vorbereiten", "  release vorbereiten "},
	}
	for _, p := range same {
		if !SameWork(p[0], p[1]) {
			t.Errorf("SameWork(%q, %q) = false, want true", p[0], p[1])
		}
	}
	different := [][2]string{
		{"educa/educa #865: Deploy-CI", "educa/educa #866: Deploy-CI"},
		{"educa/educa #110: Stundenplan", "rub-medizin/educa #110: Stundenplan"},
		{"educa/educa #865: Deploy-CI", "educa/educa !865: Deploy-CI"},
		{"#865 Deploy-CI", "#865 Kein Migrationsschritt"},
		{"Release vorbereiten", "Release prüfen"},
	}
	for _, p := range different {
		if SameWork(p[0], p[1]) {
			t.Errorf("SameWork(%q, %q) = true, want false", p[0], p[1])
		}
	}
}
