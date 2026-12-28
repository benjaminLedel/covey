package mailbox

import (
	"reflect"
	"strings"
	"testing"

	"covey/internal/netguard"
)

func TestWaitingForMail(t *testing.T) {
	for key, want := range map[string]string{
		"mail:Ada@Example.org": "mail:ada@example.org", "mail: @Example.org": "mail:example.org",
		"mail:mail.example.co.uk": "mail:mail.example.co.uk",
		"mail:com":                "", "mail:co.uk": "", "mail:": "", "mail:every body": "", "mail:*": "",
	} {
		got, err := CleanWait(key)
		if (err == nil) != (want != "") || (want != "" && got != want) {
			t.Errorf("CleanWait(%q) = %q, %v", key, got, err)
		}
	}
	for _, c := range []struct {
		key, sender string
		want        bool
	}{
		{"mail:example.org", "code@Example.org", true}, {"mail:example.org", "code@mail.example.org", true},
		{"mail:example.org", "code@badexample.org", false}, {"mail:example.org", "", false},
		{"mail:ada@example.org", "ada@example.org", true}, {"mail:ada@example.org", "bo@example.org", false},
	} {
		if Matches(c.key, c.sender) != c.want {
			t.Errorf("Matches(%q, %q) is not %v", c.key, c.sender, c.want)
		}
	}
}

func TestEnteredAccess(t *testing.T) {
	e := Entered{Address: "Ada@Example.org", Password: "p:w", IMAP: Endpoint{Host: "imap.example.org", Security: "tls"},
		SMTP: Endpoint{Host: "smtp.example.org", Port: 465, Security: "tls"}}
	a, token, url, err := e.Access()
	if err != nil || a != "ada@example.org" || token != "ada@example.org:p:w" || url != "imaps://imap.example.org:993 smtps://smtp.example.org:465" {
		t.Fatalf("%q %q %q %v", a, token, url, err)
	}
	e.User, e.Checked = "ada", true
	if _, token, url, err = e.Access(); err != nil || token != "ada:p:w" ||
		url != "imaps://imap.example.org:993?checks=all smtps://smtp.example.org:465?from=ada%40example.org" {
		t.Fatalf("%q %q %v", token, url, err)
	}
	for name, broken := range map[string]func(*Entered){
		"no password": func(e *Entered) { e.Password = "" }, "a second address in the host": func(e *Entered) { e.IMAP.Host = "x smtp://y" },
		"no encryption": func(e *Entered) { e.SMTP.Security = "none" }, "a colon in the user": func(e *Entered) { e.User = "a:b" },
		"a port that is none": func(e *Entered) { e.IMAP.Port = 70000 }, "no address": func(e *Entered) { e.Address = "ada" },
	} {
		bad := e
		broken(&bad)
		if _, _, _, err := bad.Access(); err == nil {
			t.Errorf("accepted with %s", name)
		} else if strings.Contains(err.Error(), "p:w") {
			t.Errorf("%s: the password is in the error", name)
		}
	}
}

func TestMailServer(t *testing.T) {
	cow, err := Server{Kind: KindMailcow, Domain: "@Example.org", API: "mail.example.org/", Key: " k "}.Clean()
	if err != nil || cow.API != "https://mail.example.org" || cow.Domain != "example.org" || cow.Key != "k" {
		t.Fatalf("%+v %v", cow, err)
	}
	if admin, params := cow.Admin(); admin.BaseURL != "mail.example.org" || params["api"] != cow.API || cow.System() != "email" {
		t.Fatalf("%+v %v", admin, params)
	}
	// The key stays with its server.
	if got := (Server{Kind: KindMailcow, Domain: "other.example.org", API: "mail.example.org"}).Merge(cow); got.Key != "k" {
		t.Fatal("a new domain asks for the key again")
	}
	if got := (Server{Kind: KindMailcow, Domain: "example.org", API: "https://evil.example.net"}).Merge(cow); got.Key != "" {
		t.Fatal("the key went to another server")
	}
	guid := "00000000-0000-0000-0000-000000000001"
	ms := Server{Kind: KindMicrosoft, Domain: "example.org", Key: "t:setup:s", App: "t:mail:s", Licence: guid, Country: "de"}
	if got, err := ms.Clean(); err != nil || got.Country != "DE" || got.System() != "m365" {
		t.Fatalf("%+v %v", got, err)
	}
	same := ms
	same.App = same.Key
	if _, err := same.Clean(); err == nil {
		t.Fatal("the agents would get the app that creates users")
	}
	for _, s := range []Server{{}, {Kind: KindMailcow, Domain: "example.org", Key: "k"}, {Kind: KindMailcow, Domain: "example.org", Key: "k", API: "http://mail.example.org"},
		{Kind: KindMailcow, Domain: "nodot", Key: "k", API: "https://m.example.org"}, {Kind: KindMailcow, Domain: "example.org", API: "https://m.example.org"}} {
		if _, err := s.Clean(); err == nil {
			t.Errorf("accepted: %+v", s)
		}
	}
}

func TestNames(t *testing.T) {
	for in, ok := range map[string]bool{"Ada": true, "ada.b-c": true, "": false, "a b": false, ".ada": false, "a..b": false, "postmaster": false, "ada@x": false} {
		if _, err := CleanLocal(in); (err == nil) != ok {
			t.Errorf("CleanLocal(%q): %v", in, err)
		}
	}
}

func TestHosts(t *testing.T) {
	for _, c := range []struct {
		system, url string
		want        []string
	}{
		{"email", "mail.example.org", []string{"mail.example.org"}},
		{"email", "imaps://imap.example.org:993?checks=all smtp://smtp.example.org:587", []string{"imap.example.org", "smtp.example.org"}},
		{"m365", "ada@example.org", []string{"graph.microsoft.com", "login.microsoftonline.com"}},
		{"m365", "ada@example.org graph=https://graph.example.net login=https://login.example.net", []string{"graph.example.net", "login.example.net"}},
	} {
		if got := Hosts(c.system, c.url); !reflect.DeepEqual(got, c.want) {
			t.Errorf("Hosts(%s, %q) = %v", c.system, c.url, got)
		}
	}
}

func TestAutoconfig(t *testing.T) {
	raw := `<clientConfig version="1.1"><emailProvider id="example.org">
	<incomingServer type="pop3"><hostname>pop.example.org</hostname><port>995</port><socketType>SSL</socketType></incomingServer>
	<incomingServer type="imap"><hostname>plain.example.org</hostname><port>143</port><socketType>plain</socketType></incomingServer>
	<incomingServer type="imap"><hostname>imap.%EMAILDOMAIN%</hostname><port>993</port><socketType>SSL</socketType><username>%EMAILLOCALPART%</username></incomingServer>
	<outgoingServer type="smtp"><hostname>smtp.example.org</hostname><port>587</port><socketType>STARTTLS</socketType></outgoingServer>
	</emailProvider></clientConfig>`
	f, ok := parseAutoconfig([]byte(raw), "ada@example.org")
	if !ok || *f.IMAP != (Endpoint{"imap.example.org", 993, "tls"}) || *f.SMTP != (Endpoint{"smtp.example.org", 587, "starttls"}) || f.User != "ada" {
		t.Fatalf("%+v %+v %+v", f, f.IMAP, f.SMTP)
	}
	if _, ok := parseAutoconfig([]byte("<html>"), "ada@example.org"); ok {
		t.Fatal("a web page is no configuration")
	}
}

func TestEveryAddressIsChecked(t *testing.T) {
	ctx := netguard.Guard(t.Context())
	for _, url := range []string{"imaps://192.0.2.1:993 smtp://127.0.0.1:587", "imaps://192.0.2.1;smtp://[::1]:25"} {
		if netguard.CheckURL(ctx, url) == nil {
			t.Errorf("the second address of %q was not looked at", url)
		}
	}
	if err := netguard.CheckURL(ctx, "imaps://192.0.2.1:993 smtp://192.0.2.2:587"); err != nil {
		t.Error(err)
	}
}
