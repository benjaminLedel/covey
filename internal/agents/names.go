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
	"unicode"
	"unicode/utf8"
)

// A bird that is also a word for a person in the language — the fool, the odd
// one, the thief — is left out of the surnames.
type namePool struct{ firstNames, surnames []string }

// A trade is a kind of work and the birds that go with it (#901).
type trade struct {
	de, en []string
	// What a job is recognised by, in lower case and in several languages. A
	// word of up to four letters has to begin a word of the text, a longer one
	// may stand anywhere in it: German joins its nouns.
	words []string
	// The target systems this work is usually done in, the likeliest first
	// (systems.go).
	systems []string
}

var trades = []trade{
	// Hiring and the staff: who builds the nest.
	{
		de:      []string{"Nestler", "Vogelsang", "Schwalbe", "Amsel"},
		en:      []string{"Nestor", "Partridge", "Birdsall", "Wingfield"},
		words:   []string{"bewerb", "recruit", "rekrut", "recrut", "reclut", "hiring", "einstellung neuer", "onboarding", "human resources", "personalab", "personalwes", "personalentw", "kandidat", "candidat", "採用", "招聘"},
		systems: []string{"email", "m365"},
	},
	// Customers: at home near people, and reliably back.
	{
		de:      []string{"Schwalbe", "Storch", "Amsel", "Sperling", "Schwanitz"},
		en:      []string{"Swift", "Martin", "Partridge", "Fairweather", "Swann"},
		words:   []string{"support", "kunden", "customer", "ticket", "helpdesk", "hotline", "reklamation", "beschwerde", "complaint", "kundendienst", "clientes", "clienti", "klient", "klant", "soporte", "客户", "客服", "サポート", "顧客"},
		systems: []string{"zendesk", "salesforce", "email", "teams"},
	},
	// The post: messengers.
	{
		de:      []string{"Taubert", "Schwalbe", "Storch", "Kranich"},
		en:      []string{"Culver", "Swift", "Wingate", "Martin"},
		words:   []string{"mail", "posteingang", "postfach", "inbox", "briefpost", "correo", "courriel", "boîte de", "poczt", "メール", "邮件"},
		systems: []string{"email", "m365"},
	},
	// Knowledge, documents and the law: owls.
	{
		de:      []string{"Eulenberg", "Uhlenhorst", "Uhland"},
		en:      []string{"Howlett", "Ravenscroft", "Merlin"},
		words:   []string{"wissensda", "wissensma", "knowledge", "wiki", "dokument", "document", "handbuch", "archiv", "vertrag", "verträge", "contract", "legal", "jurist", "rechtlich", "datenschutz", "compliance", "文档", "法務", "文書"},
		systems: []string{"confluence", "sharepoint", "nextcloud"},
	},
	// Research and analysis: a sharp eye from above.
	{
		de:      []string{"Falk", "Milan", "Adler", "Falkenstein", "Sperber"},
		en:      []string{"Falconer", "Kestrel", "Peregrine", "Hawkins", "Merlin"},
		words:   []string{"recherch", "research", "analys", "analyz", "analiz", "markt", "wettbewerb", "competit", "beobacht", "quellen", "investig", "ricerc", "onderzo", "pesquis", "badani", "daten", "data", "調査", "分析", "研究"},
		systems: []string{"browser", "confluence", "sharepoint"},
	},
	// Development: the craftsmen among them.
	{
		de:      []string{"Specht", "Kleiber", "Weber", "Zeisler"},
		en:      []string{"Weaver", "Wren", "Siskin", "Nuthall"},
		words:   []string{"entwickl", "develop", "code", "software", "programm", "engineer", "devops", "backend", "frontend", "deploy", "pull request", "merge request", "desarroll", "dévelop", "svilupp", "ontwikkel", "desenvolv", "開発", "开发"},
		systems: []string{"github", "gitlab", "jira", "dev"},
	},
	// Testing and review: the one that looks over a shoulder.
	{
		de:      []string{"Kiebitz", "Sperber", "Habicht", "Reiher"},
		en:      []string{"Kestrel", "Heron", "Linnet", "Plover"},
		words:   []string{"test", "qualität", "quality", "review", "prüft", "prüfung", "qa", "fehler", "bugs", "audit", "kontrolle", "calidad", "qualité", "qualità", "kwaliteit", "jakoś", "テスト", "測试", "测试", "品質"},
		systems: []string{"browser", "jira", "gitlab", "github"},
	},
	// Money: gold, and those that lay in stores.
	{
		de:      []string{"Goldammer", "Goldhahn", "Kleiber", "Rabenau"},
		en:      []string{"Goldcrest", "Goldfinch", "Drake", "Ravenscroft"},
		words:   []string{"rechnung", "buchhalt", "finanz", "financ", "invoice", "accounting", "kosten", "budget", "zahlung", "payment", "mahnung", "controlling", "factur", "fattur", "contabil", "comptab", "księgow", "会計", "財務", "财务", "请求書", "发票"},
		systems: []string{"email", "sharepoint", "nextcloud", "m365"},
	},
	// Writing and marketing: the songbirds.
	{
		de:      []string{"Zeisig", "Lerche", "Pirol", "Stieglitz", "Girlitz", "Lerchenfeld"},
		en:      []string{"Lark", "Nightingale", "Linnet", "Larkin", "Larkspur"},
		words:   []string{"text", "redaktion", "marketing", "content", "schreib", "writing", "writer", "copywrit", "blog", "social media", "presse", "kommunikation", "communication", "übersetz", "translat", "newsletter", "kampagne", "campaign", "redacc", "rédac", "redazion", "翻訳", "翻译", "写作"},
		systems: []string{"browser", "sharepoint", "searchconsole"},
	},
	// Sales: seen and heard from afar.
	{
		de:      []string{"Fink", "Finkenau", "Adler", "Falkenstein"},
		en:      []string{"Finch", "Swann", "Drake", "Finchley"},
		words:   []string{"vertrieb", "sales", "angebot", "akquis", "verkauf", "ventas", "ventes", "vendit", "verkoop", "sprzeda", "vendas", "leads", "crm", "営業", "销售"},
		systems: []string{"salesforce", "email", "m365"},
	},
	// Security and operations: the crane keeps watch.
	{
		de:      []string{"Kranich", "Habicht", "Adler", "Kranichfeld"},
		en:      []string{"Crane", "Falconer", "Drake", "Cranford"},
		words:   []string{"sicherheit", "security", "überwach", "monitor", "infrastru", "betrieb", "operations", "server", "incident", "netzwerk", "network", "vulnerab", "schwachstell", "segurid", "sécurit", "sicurezz", "beveilig", "bezpiecz", "セキュリティ", "安全", "監視"},
		systems: []string{"dev", "gitlab", "github"},
	},
	// Planning and assistance: they travel in formation, and on time.
	{
		de:      []string{"Kranich", "Kranichfeld", "Storch", "Schwalbe"},
		en:      []string{"Crane", "Cranford", "Heron", "Swanwick"},
		words:   []string{"termin", "kalender", "calendar", "projekt", "project", "planung", "planning", "assisten", "koordin", "coordin", "schedul", "reise", "travel", "besprechung", "meeting", "meilenstein", "milestone", "delivery", "agenda", "予定", "日程", "项目"},
		systems: []string{"m365", "jira", "teams", "email"},
	},
}

// fitting returns the surnames for the work a text describes, nil where it is
// not recognised.
func fitting(work string, german bool) []string {
	t := tradeOf(work)
	switch {
	case t == nil:
		return nil
	case german:
		return t.de
	}
	return t.en
}

// tradeOf recognises the kind of work in a text, nil where it is none of these. The longer the words that were found, the surer the match, and
// what stands first — a role's name, how somebody begins — counts twice.
func tradeOf(work string) *trade {
	work = strings.ToLower(work)
	if rs := []rune(work); len(rs) > 40 {
		work = string(rs[:40]) + "\n" + work
	}
	starts := " " + strings.Join(strings.FieldsFunc(work, func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsDigit(r)
	}), " ")
	best, found := 0, (*trade)(nil)
	for i := range trades {
		score := 0
		for _, w := range trades[i].words {
			hits := strings.Count(work, w)
			n := utf8.RuneCountInString(w)
			ideographs := len(w) == 3*n
			if ideographs {
				score += 3 * n * min(hits, 2)
			} else {
				if n <= 4 {
					hits = strings.Count(starts, " "+w)
				}
				score += n * min(hits, 2)
			}
		}
		if score > best {
			best, found = score, &trades[i]
		}
	}
	return found
}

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
	if isGerman(lang) {
		return poolDE
	}
	return poolEN
}

func isGerman(lang string) bool { return strings.HasPrefix(strings.ToLower(lang), "de") }

// #nosec G404 — a name, not a secret (see the note at the import).
func pick(list []string) string { return list[rand.Intn(len(list))] }

// RolledName is one roll: the display name and the slug derived from it.
type RolledName struct {
	Name string `json:"name"`
	Slug string `json:"slug"`
}

// RollName proposes an agent name for the given language. work says what the
// agent is for, in whatever words there are; the surname fits it where it is
// recognised, and is any of them where it is not. taken are the display
// names in use: many places show the first name alone, so one that is already
// there is not proposed again while others are left.
func RollName(lang, work string, taken ...string) RolledName {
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
	surnames := fitting(work, isGerman(lang))
	if surnames == nil {
		surnames = p.surnames
	}
	name := pick(free) + " " + pick(surnames)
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
