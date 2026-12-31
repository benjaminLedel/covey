package httpapi

import (
	"regexp"
	"testing"
)

func TestFailureCause(t *testing.T) {
	for text, want := range map[string]string{
		"You've hit your org's monthly spend limit · ask your admin":                          "limit",
		"API Error: 429 rate_limit_error":                                                     "limit",
		"turn limit reached (40 turns) — run cut off before it produced a result":             "turns",
		"ERROR: could not extend file \"base/1/2\": No space left on device (SQLSTATE 53100)": "disk",
		"OAuth token has expired":                                                             "credential",
		"API Error: Couldn't connect through your proxy (ERR_PROXY_TUNNEL)":                   "connection",
		"The stream broke off 3 times, last: fetch failed":                                    "connection",
		"claude exit: exit status 1":                                                          "crash",
		"":                                                                                    "other",
	} {
		if got := failureCause(text); got != want {
			t.Errorf("%q: %s, want %s", text, got, want)
		}
	}
}

func TestLookingActions(t *testing.T) {
	looking := regexp.MustCompile(lookingActions)
	for action, want := range map[string]bool{
		"gitlab:list_issues": true, "gitlab:checkout": true, "browser:content": true, "covey:wiki_append": true, "covey:set_stage": true,
		"gitlab:comment_internal": false, "gitlab:commit": false, "gitlab:set_state": false, "covey:create_task": false,
		"browser:click": false, "email:reply": false, "shop:listen": false,
	} {
		if got := looking.MatchString(action); got != want {
			t.Errorf("%s: %v, want %v", action, got, want)
		}
	}
}
