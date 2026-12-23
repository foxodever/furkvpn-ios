package furkcore

import (
	"encoding/json"
	"regexp"
	"strings"
	"unicode"
)

// Settings → «Проксировать сервера»: which servers may be reached through a bypass server when the network
// doesn't let them through, and through which ones. A port of the Android app's ChainServers and of
// WhitelistRules.named / chainVias; the lists come from the "whitelist" block of the app's config
// (chainHome, chainServers, chainVia), and the defaults stand in for the ones it doesn't have.

const (
	// Without the API's list: this many auto-selects for white lists at most.
	maxChainVias = 3
	// Each one that doesn't answer costs the look some seconds.
	maxListedVias = 6
)

// 🇪🇺 LTE 🎲: the first to go through — its servers leave Russia themselves, on a way that is kept working.
var firstChainVia = []string{"🇪🇺", "LTE", "🎲"}

// Hysteria, WireGuard, mKCP and QUIC, by what the list shows under the server's name: only TCP can be sent
// through another server.
var udpSummaries = []string{"hysteria", "wireguard", "mkcp", "quic"}

type chainServer struct {
	Key     string `json:"key"`
	Remarks string `json:"remarks"`
	Kind    string `json:"kind"`
	Flag    string `json:"flag"`
	Title   string `json:"title"`
	Summary string `json:"summary"`
}

func (s chainServer) separator() bool { return s.Kind == "SEPARATOR" }

// javaSpace is Java's Character.isWhitespace, which the Android app tells the words of a name apart with:
// the non-breaking spaces are not spaces for it.
func javaSpace(r rune) bool {
	return unicode.IsSpace(r) && r != 0x00A0 && r != 0x2007 && r != 0x202F && r != 0x0085
}

// plainRune: letters, digits and keyboard punctuation — what a name reads as ("Франция #2", "Польша (МТС)").
// Everything else counts as emoji.
func plainRune(r rune) bool {
	return unicode.IsLetter(r) || unicode.IsDigit(r) || (r >= 0x21 && r <= 0x7E)
}

// plainText is the name without its emoji: "франция #2" for "🇫🇷 Франция #2 ⚡🤖" (given in lower case).
func plainText(text string) string {
	var b strings.Builder
	for _, r := range text {
		if plainRune(r) {
			b.WriteRune(r)
		} else {
			b.WriteRune(' ')
		}
	}
	return strings.Join(strings.Fields(b.String()), " ")
}

// emojiRuns are the emoji of a name, each run of them as it is written ("🇪🇺🦊", "🎲🤖").
func emojiRuns(text string) []string {
	var b strings.Builder
	for _, r := range text {
		if plainRune(r) || javaSpace(r) {
			b.WriteRune(' ')
		} else {
			b.WriteRune(r)
		}
	}
	return strings.Fields(b.String())
}

// serverNamed tells whether name, an item of a list in the API (chainServers, chainVia), is the server
// called remarks. The name's text must be the server's whole name without its emoji, and the name's emoji
// must be among the server's: "Франция" is "🇫🇷 Франция⚡🤖" and not "🇫🇷 Франция #2 ⚡🤖"; "🇪🇺 Автовыбор LTE"
// is the European auto-select and not "🇷🇺 Автовыбор LTE 🎲🤖". "*" in the text stands for anything
// ("Франция*": all the French ones), and emoji alone ("🇪🇺🦊") go with any text.
func serverNamed(remarks string, name string) bool {
	wanted := normalizeName(name)
	text := plainText(wanted)
	emoji := emojiRuns(wanted)
	if text == "" && len(emoji) == 0 {
		return false
	}
	own := normalizeName(remarks)
	for _, e := range emoji {
		if !strings.Contains(own, e) {
			return false
		}
	}
	if text == "" {
		return true
	}
	ownText := plainText(own)
	if !strings.Contains(text, "*") {
		return text == ownText
	}
	parts := strings.Split(text, "*")
	for i, p := range parts {
		parts[i] = regexp.QuoteMeta(p)
	}
	pattern, err := regexp.Compile("^(?s)" + strings.Join(parts, ".*") + "$")
	return err == nil && pattern.MatchString(ownText)
}

// serverMatches: all the words appear in the server's name ("LTE" and "🎲").
func serverMatches(s chainServer, words []string) bool {
	return !s.separator() && nameHasAll(s.Remarks, words)
}

func overUDP(s chainServer) bool {
	summary := strings.ToLower(s.Summary)
	for _, word := range udpSummaries {
		if summary != "" && strings.Contains(summary, word) {
			return true
		}
	}
	return false
}

// chainVias lists the servers entry can be reached through when the network doesn't let it through, best
// first; the app tries them in this order. The ones the API names (chainVia); without that list the
// auto-selects for white lists, the European one first; without any, one bypass server. Empty: entry is a
// white-list server itself or one of those the others go through, or there is nothing to go through.
// selectable: the subscription's servers without the separators.
func chainVias(entry chainServer, selectable []chainServer, c whitelistConfig) []chainServer {
	if entry.separator() || nameHasAny(entry.Remarks, c.PingServers) || nameHasAny(entry.Remarks, c.BypassServer) ||
		nameHasAll(entry.Remarks, c.LteServer) {
		return nil
	}
	var result []chainServer
	seen := map[string]bool{}
	add := func(s chainServer) {
		if !seen[s.Key] {
			seen[s.Key] = true
			result = append(result, s)
		}
	}
	if c.ChainVia != nil {
		for _, name := range *c.ChainVia {
			for _, s := range selectable {
				if serverNamed(s.Remarks, name) {
					add(s)
				}
			}
		}
		if seen[entry.Key] {
			return nil
		}
		if len(result) > maxListedVias {
			result = result[:maxListedVias]
		}
		return result
	}
	for _, s := range selectable {
		if serverMatches(s, firstChainVia) {
			add(s)
		}
	}
	for _, s := range selectable {
		if serverMatches(s, c.LteServer) {
			add(s)
		}
	}
	if len(result) > maxChainVias {
		result = result[:maxChainVias]
	}
	if len(result) == 0 {
		for _, s := range selectable {
			if nameHasAny(s.Remarks, c.BypassServer) {
				return []chainServer{s}
			}
		}
	}
	return result
}

type chainLists struct {
	// What the API says for those who haven't touched the switch (chainHome; on without the key).
	On bool `json:"on"`
	// The servers that could go through a bypass, each section's header before them (a header stays when
	// something under it does). Empty: the subscription has nothing to go through.
	Candidates []string `json:"candidates"`
	// On unless the user says otherwise.
	Defaults []string `json:"defaults"`
	// What each candidate is tried through, in order.
	Vias map[string][]string `json:"vias"`
}

func chainListsOf(servers []chainServer, c whitelistConfig) chainLists {
	lists := chainLists{On: c.ChainHome == nil || *c.ChainHome, Candidates: []string{}, Defaults: []string{}, Vias: map[string][]string{}}
	var selectable []chainServer
	for _, s := range servers {
		if !s.separator() {
			selectable = append(selectable, s)
		}
	}
	type candidate struct {
		server  chainServer
		section string
	}
	var candidates []candidate
	header, section := "", ""
	for _, s := range servers {
		if s.separator() {
			header, section = s.Key, s.Key
			continue
		}
		if overUDP(s) {
			continue
		}
		vias := chainVias(s, selectable, c)
		if len(vias) == 0 {
			continue
		}
		if header != "" {
			lists.Candidates = append(lists.Candidates, header)
			header = ""
		}
		lists.Candidates = append(lists.Candidates, s.Key)
		keys := make([]string, len(vias))
		for i, via := range vias {
			keys[i] = via.Key
		}
		lists.Vias[s.Key] = keys
		candidates = append(candidates, candidate{s, section})
	}
	if c.ChainServers != nil {
		// The servers the API names.
		for _, cand := range candidates {
			for _, name := range *c.ChainServers {
				if serverNamed(cand.server.Remarks, name) {
					lists.Defaults = append(lists.Defaults, cand.server.Key)
					break
				}
			}
		}
		return lists
	}
	// Without that list the main server of each country, the first with its flag in its section: the others
	// of the country ("#2", "#3", "(МТС)") are other ways into the same place, and the bypass servers often
	// don't let those through. The auto-selects over all the home servers (above the sections, or with the
	// dice) would send the checks of dozens of servers through a bypass.
	seen := map[string]bool{}
	for _, cand := range candidates {
		if cand.section == "" || nameHasAll(cand.server.Remarks, c.WifiServer) {
			continue
		}
		// Without a flag there is no telling the countries apart: each is its own.
		country := cand.server.Flag
		if country == "" {
			country = cand.server.Title
		}
		if id := cand.section + "|" + country; !seen[id] {
			seen[id] = true
			lists.Defaults = append(lists.Defaults, cand.server.Key)
		}
	}
	return lists
}

// ChainLists answers everything the app asks about «Проксировать сервера» for a subscription. serversJSON:
// all its entries in order, separators too — [{"key", "remarks", "kind", "flag", "title", "summary"}];
// configJSON: the "whitelist" block of the app's config. JSON {"on": what the API's switch says,
// "candidates": [keys, section headers among them], "defaults": [keys], "vias": {key: [keys to go through]}}.
func ChainLists(serversJSON string, configJSON string) string {
	var servers []chainServer
	_ = json.Unmarshal([]byte(serversJSON), &servers)
	b, _ := json.Marshal(chainListsOf(servers, parseWhitelistConfig(configJSON)))
	return string(b)
}
