package agents

// The name generator. A covey is a small flock of birds, and its agents are
// named after that: a short, uncommon first name and a surname from the world
// of birds — "Runa Zeisig", "Silas Wren". A name a person could have, in front
// of customers as well as colleagues, and still recognisably covey's (#900).
//
// It used to live in the frontend only. Setup and the People department need it
// server-side now (spec/20), and a second generator would drift from the first
// — so it lives here and the interface asks for a roll.
//
// Names are rolled rather than derived: an agent called `support-agent-2` is an
// artefact of a process, an agent called Runa Zeisig is a colleague.

// math/rand and not crypto/rand, deliberately, and the #nosec G404 below says
// so: nothing here guards anything. What has to be unique is the slug, and that
// is the database's job, not the dice's.
import (
	"math/rand"
	"regexp"
	"strings"
)

// A bird that is also a word for a person in the language — the fool, the odd
// one, the thief — is left out of the surnames.
type namePool struct{ firstNames, surnames []string }

var poolDE = namePool{
	firstNames: []string{
		"Runa", "Jonte", "Mira", "Tomke", "Enno", "Fenja", "Levin", "Juna",
		"Bente", "Arvid", "Malea", "Keno", "Smilla", "Joris", "Tilda", "Henrik",
		"Liv", "Mattis", "Romy", "Silas", "Alma", "Bosse", "Ronja", "Eske",
		"Nela", "Thore", "Ylva", "Carlo", "Edda", "Lasse", "Marit", "Veit",
		"Svea", "Kilian", "Tamme", "Leni", "Jorin", "Hedda", "Milo", "Wiebke",
		"Anton", "Selma", "Rune", "Greta", "Tjark", "Nuria", "Emil", "Janne",
		"Orla", "Vico", "Maja", "Leif", "Isa", "Matteo", "Femke", "Till",
		"Rieke", "Aaron", "Noemi", "Lunis",
	},
	surnames: []string{
		"Zeisig", "Sperling", "Falk", "Kranich", "Stieglitz", "Pirol", "Habicht", "Lerche",
		"Amsel", "Fink", "Specht", "Storch", "Reiher", "Wachtel", "Milan", "Kiebitz",
		"Sperber", "Kleiber", "Adler", "Schwalbe", "Girlitz", "Goldammer", "Eisvogel", "Vogelsang",
		"Federspiel", "Birkenfeld", "Lindenhain", "Morgenflug", "Nestler", "Auerhahn", "Falkenstein", "Kranichfeld",
		"Finkenau", "Lerchenfeld", "Sperlingsberg", "Rabenau", "Adlerfeld", "Schwanitz", "Zeisler", "Amselgrund",
	},
}

var poolEN = namePool{
	firstNames: []string{
		"Juno", "Silas", "Mira", "Otis", "Willa", "Ezra", "Nola", "Felix",
		"Isla", "Hugo", "Maeve", "Jonah", "Thea", "Amos", "Lena", "Caleb",
		"Ada", "Miles", "Freya", "Arlo", "Nora", "Jasper", "Elsie", "Rowan",
		"Iris", "Theo", "Della", "Asher", "Marlo", "Clara", "Emmett", "Vera",
		"Leo", "Hazel", "Rufus", "Ines", "Milo", "Greta", "Owen", "Ione",
		"Tessa", "Nico", "Alma", "Reid", "Cleo", "Ellis", "Runa", "Dara",
		"Louis", "Pia", "Tobin", "Selma", "Hollis", "Esme", "Lowell", "Anya",
		"Cormac", "Liv", "Desmond", "Orla",
	},
	surnames: []string{
		"Finch", "Wren", "Sparrow", "Starling", "Swift", "Heron", "Lark", "Crane",
		"Kestrel", "Linnet", "Partridge", "Nightingale", "Merlin", "Teal", "Plover", "Peregrine",
		"Drake", "Avocet", "Goldcrest", "Siskin", "Martin", "Swann", "Falconer", "Birdsall",
		"Featherstone", "Fairweather", "Larkin", "Ravenscroft", "Hawkins", "Finchley", "Cranford", "Wingfield",
		"Larkspur", "Nestor", "Hawthorne", "Kingfisher", "Wingate", "Swanwick", "Herondale", "Birdwood",
	},
}

// poolFor: German names for a German interface, the English ones for every
// other language.
func poolFor(lang string) namePool {
	if strings.HasPrefix(strings.ToLower(lang), "de") {
		return poolDE
	}
	return poolEN
}

// #nosec G404 — a name, not a secret (see the note at the import).
func pick(list []string) string { return list[rand.Intn(len(list))] }

// RolledName is one roll: the display name and the slug derived from it.
type RolledName struct {
	Name string `json:"name"`
	Slug string `json:"slug"`
}

// RollName proposes an agent name for the given language. taken are the display
// names in use: many places show the first name alone, so one that is already
// there is not proposed again while others are left.
func RollName(lang string, taken ...string) RolledName {
	p := poolFor(lang)
	used := make(map[string]bool, len(taken))
	for _, name := range taken {
		if f := strings.Fields(strings.ToLower(name)); len(f) > 0 {
			used[f[0]] = true
		}
	}
	free := make([]string, 0, len(p.firstNames))
	for _, first := range p.firstNames {
		if !used[strings.ToLower(first)] {
			free = append(free, first)
		}
	}
	if len(free) == 0 {
		free = p.firstNames
	}
	name := pick(free) + " " + pick(p.surnames)
	return RolledName{Name: name, Slug: Slugify(name)}
}

var slugKill = regexp.MustCompile(`[^a-z0-9]+`)

// Slugify turns a display name into the slug that ends up in URLs and in the
// webhook address. Kept identical to the frontend's version — the field is
// filled in live while typing there.
func Slugify(name string) string {
	s := strings.ToLower(name)
	for from, to := range map[string]string{"ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss"} {
		s = strings.ReplaceAll(s, from, to)
	}
	return strings.Trim(slugKill.ReplaceAllString(s, "-"), "-")
}
