package furkcore

import (
	"encoding/json"
	"fmt"
	"reflect"
	"strings"
	"testing"
)

func chainEntry(remarks string, kind string, summary string) chainServer {
	flag, title := splitFlag(remarks)
	return chainServer{Key: remarks + "#1", Remarks: remarks, Kind: kind, Flag: flag, Title: title, Summary: summary}
}

func plainServer(remarks string) chainServer {
	return chainEntry(remarks, "SERVER", "VLESS · TCP · TLS")
}
func autoServer(remarks string) chainServer { return chainEntry(remarks, "AUTO", "") }
func headerEntry(title string) chainServer  { return chainEntry(title, "SEPARATOR", "") }

// The list as the panel sends it: auto-selects on top, home servers, then the bypass servers.
var chainSubscription = []chainServer{
	autoServer("🇪🇺 Автовыбор Wi-Fi 🎲"),
	autoServer("🇷🇺 Автовыбор LTE 🎲🤖"),
	autoServer("🇪🇺 Автовыбор LTE 🎲🤖"),
	headerEntry("Приватные сервера"),
	plainServer("🇸🇪 Швеция (Wi-Fi)⚡️🤖"),
	plainServer("🇸🇪 Швеция (Белые Списки)⚡️"),
	headerEntry("Домашние (Wi-Fi)"),
	autoServer("🇫🇷 Франция⚡️🤖"),
	plainServer("🇫🇷 Франция #2 ⚡️🤖"),
	chainEntry("🇫🇷 Франция Hysteria ⚡️🤖", "SERVER", "HYSTERIA2 · QUIC"),
	plainServer("🇫🇷 Франция⚡️🤖 (МТС)"),
	autoServer("🇸🇪 Швеция⚡️🤖🏴‍☠️"),
	plainServer("🇸🇪 Швеция #2 ⚡️🤖🏴‍☠️"),
	plainServer("🇷🇺 Москва 📺"),
	plainServer("🇷🇺 Хабаровск 📺"),
	headerEntry("Обходы (LTE)"),
	plainServer("🇷🇺🦊 Все операторы 🤖"),
	plainServer("🇪🇺🦊 Все операторы 🤖"),
}

func chainRules(extra string) whitelistConfig { return parseWhitelistConfig(extra) }

func names(keys []string) []string {
	out := make([]string, len(keys))
	for i, k := range keys {
		out[i] = strings.TrimSuffix(k, "#1")
	}
	return out
}

func serverKeys(servers []chainServer) []string {
	out := make([]string, len(servers))
	for i, s := range servers {
		out[i] = s.Remarks
	}
	return out
}

func listJSON(key string, items ...string) string {
	b, _ := json.Marshal(map[string][]string{key: append([]string{}, items...)})
	return string(b)
}

func TestWhatCanGoThroughABypass(t *testing.T) {
	// Not the white-list servers themselves, not Hysteria; a section left with nothing loses its header.
	want := []string{
		"🇪🇺 Автовыбор Wi-Fi 🎲", "Приватные сервера", "🇸🇪 Швеция (Wi-Fi)⚡️🤖", "🇸🇪 Швеция (Белые Списки)⚡️",
		"Домашние (Wi-Fi)", "🇫🇷 Франция⚡️🤖", "🇫🇷 Франция #2 ⚡️🤖", "🇫🇷 Франция⚡️🤖 (МТС)", "🇸🇪 Швеция⚡️🤖🏴‍☠️",
		"🇸🇪 Швеция #2 ⚡️🤖🏴‍☠️", "🇷🇺 Москва 📺", "🇷🇺 Хабаровск 📺",
	}
	lists := chainListsOf(chainSubscription, chainRules(""))
	if got := names(lists.Candidates); !reflect.DeepEqual(got, want) {
		t.Errorf("candidates: %v", got)
	}
	if !lists.On {
		t.Error("off without the API's key")
	}
	// Each is tried through the European auto-select first, then the other one.
	if got := names(lists.Vias["🇫🇷 Франция⚡️🤖#1"]); !reflect.DeepEqual(got, []string{"🇪🇺 Автовыбор LTE 🎲🤖", "🇷🇺 Автовыбор LTE 🎲🤖"}) {
		t.Errorf("vias: %v", got)
	}
	// Nothing to go through: nothing to offer.
	without := append(append([]chainServer{}, chainSubscription[:1]...), chainSubscription[3:15]...)
	if got := chainListsOf(without, chainRules("")); len(got.Candidates) != 0 || len(got.Defaults) != 0 {
		t.Errorf("candidates with nothing to go through: %v", got.Candidates)
	}
}

func TestTheMainServerOfEachCountryIsOnByItself(t *testing.T) {
	// The first with its flag in its section; not "#2" or "(МТС)", and not the auto-select over all of them.
	want := []string{"🇸🇪 Швеция (Wi-Fi)⚡️🤖", "🇫🇷 Франция⚡️🤖", "🇸🇪 Швеция⚡️🤖🏴‍☠️", "🇷🇺 Москва 📺"}
	if got := names(chainListsOf(chainSubscription, chainRules("")).Defaults); !reflect.DeepEqual(got, want) {
		t.Errorf("defaults: %v", got)
	}
}

func TestTheApisListReplacesTheMainServers(t *testing.T) {
	defaults := func(items ...string) []string {
		return names(chainListsOf(chainSubscription, chainRules(listJSON("chainServers", items...))).Defaults)
	}
	// By name, the main French one and not the others; not what can't go through a bypass.
	got := defaults("Франция", "Швеция #2", "Москва", "Франция Hysteria", "🇷🇺🦊 Все операторы", "Нет такого")
	if want := []string{"🇫🇷 Франция⚡️🤖", "🇸🇪 Швеция #2 ⚡️🤖🏴‍☠️", "🇷🇺 Москва 📺"}; !reflect.DeepEqual(got, want) {
		t.Errorf("listed: %v", got)
	}
	// Any of a country, all of them, none.
	if got, want := defaults("Франция*"), []string{"🇫🇷 Франция⚡️🤖", "🇫🇷 Франция #2 ⚡️🤖", "🇫🇷 Франция⚡️🤖 (МТС)"}; !reflect.DeepEqual(got, want) {
		t.Errorf("Франция*: %v", got)
	}
	if got := defaults("*"); len(got) != 10 {
		t.Errorf("*: %v", got)
	}
	if got := defaults(); len(got) != 0 {
		t.Errorf("an empty list: %v", got)
	}
}

func TestTheApisListOfBypassesDecidesWhatCanBeProxied(t *testing.T) {
	plain := chainListsOf(chainSubscription, chainRules(""))
	// Through the European fox alone: everything but the white-list servers and Hysteria, as before.
	fox := chainListsOf(chainSubscription, chainRules(listJSON("chainVia", "🇪🇺🦊")))
	if !reflect.DeepEqual(fox.Candidates, plain.Candidates) {
		t.Errorf("through the fox: %v", names(fox.Candidates))
	}
	if got := names(fox.Vias["🇷🇺 Москва 📺#1"]); !reflect.DeepEqual(got, []string{"🇪🇺🦊 Все операторы 🤖"}) {
		t.Errorf("vias through the fox: %v", got)
	}
	// Through a home server: that one is not proxied itself.
	moscow := chainListsOf(chainSubscription, chainRules(listJSON("chainVia", "Москва")))
	for _, key := range moscow.Candidates {
		if strings.Contains(key, "Москва") {
			t.Errorf("Moscow through itself: %v", names(moscow.Candidates))
		}
	}
	if got, want := names(moscow.Defaults), []string{"🇸🇪 Швеция (Wi-Fi)⚡️🤖", "🇫🇷 Франция⚡️🤖", "🇸🇪 Швеция⚡️🤖🏴‍☠️", "🇷🇺 Хабаровск 📺"}; !reflect.DeepEqual(got, want) {
		t.Errorf("defaults through Moscow: %v", got)
	}
	// Nothing named, or nothing of it in the subscription: nothing to offer.
	for _, rules := range []string{listJSON("chainVia"), listJSON("chainVia", "Нет такого")} {
		if got := chainListsOf(chainSubscription, chainRules(rules)); len(got.Candidates) != 0 {
			t.Errorf("%s: %v", rules, names(got.Candidates))
		}
	}
}

func TestTheSwitchOfTheApi(t *testing.T) {
	if !chainListsOf(chainSubscription, chainRules(`{"lteServer":["LTE","🎲"]}`)).On {
		t.Error("off without the key")
	}
	if chainListsOf(chainSubscription, chainRules(`{"chainHome":false}`)).On {
		t.Error("on with chainHome false")
	}
	// The same through the exported function, as the app asks.
	serversJSON, _ := json.Marshal(chainSubscription)
	var lists chainLists
	if err := json.Unmarshal([]byte(ChainLists(string(serversJSON), `{"chainHome":false}`)), &lists); err != nil {
		t.Fatal(err)
	}
	if lists.On || len(lists.Candidates) != 12 || len(lists.Defaults) != 4 || len(lists.Vias) != 10 {
		t.Errorf("ChainLists: %+v", lists)
	}
	if got := ChainLists("", ""); got != `{"on":true,"candidates":[],"defaults":[],"vias":{}}` {
		t.Errorf("of nothing: %s", got)
	}
}

func TestHomeServersGoThroughTheLteAutoSelectsTheEuropeanOneFirst(t *testing.T) {
	entry := func(name, kind string) chainServer {
		return chainServer{Key: name + "#1", Remarks: name, Kind: kind, Title: name}
	}
	wifiAuto := entry("🇪🇺 Автовыбор Wi-Fi 🎲", "AUTO")
	lteAuto := entry("🇷🇺 Автовыбор LTE 🎲", "AUTO")
	nl := entry("🇳🇱 Нидерланды ⚡", "SERVER")
	bypass := entry("🇷🇺🦊 Все операторы ⚡️ (-Йота)", "SERVER")
	euLte := entry("🇪🇺 Автовыбор LTE 🎲🤖", "AUTO")
	allLte := entry("🇫🇲 Автовыбор LTE 🎲🤖 (Все серверы)", "AUTO")
	fox := entry("🇪🇺🦊 Все операторы 🤖", "SERVER")
	servers := []chainServer{wifiAuto, lteAuto, nl, bypass}
	all := []chainServer{wifiAuto, allLte, lteAuto, euLte, nl, bypass}
	config := chainRules("")
	check := func(what string, got []chainServer, want ...chainServer) {
		t.Helper()
		if len(got) == 0 && len(want) == 0 {
			return
		}
		if !reflect.DeepEqual(got, want) {
			t.Errorf("%s: %v", what, serverKeys(got))
		}
	}
	// The European one first, then the others as the subscription lists them.
	check("a home server", chainVias(nl, all, config), euLte, allLte, lteAuto)
	check("the Wi-Fi auto-select", chainVias(wifiAuto, all, config), euLte, allLte, lteAuto)
	// Without the European one: the LTE auto-select there is; without any: one bypass server.
	check("without the European one", chainVias(nl, servers, config), lteAuto)
	check("without auto-selects", chainVias(nl, []chainServer{wifiAuto, nl, bypass}, config), bypass)
	// A white-list server needs no bypass, and without bypass servers there is nothing to go through.
	check("a bypass", chainVias(bypass, all, config))
	check("an LTE auto-select", chainVias(lteAuto, all, config))
	check("nothing to go through", chainVias(nl, []chainServer{wifiAuto, nl}, config))
	check("a header", chainVias(entry("⬇️ Обходы ⬇️", "SEPARATOR"), all, config))

	// The API names the servers to go through.
	named := []chainServer{wifiAuto, lteAuto, euLte, nl, bypass, fox}
	// In the order of the API's list, whatever the subscription's.
	listed := chainRules(listJSON("chainVia", "🇪🇺🦊 Все операторы", "🇪🇺 Автовыбор LTE", "Нет такого"))
	check("listed", chainVias(nl, named, listed), fox, euLte)
	// A name several servers have: all of them, as the subscription lists them, each once.
	check("a shared name", chainVias(nl, named, chainRules(listJSON("chainVia", "Автовыбор LTE", "🇪🇺 Автовыбор LTE"))), lteAuto, euLte)
	// No more than six, however many are named.
	var many []chainServer
	for i := 1; i <= 9; i++ {
		many = append(many, entry(fmt.Sprintf("🇷🇺 Обход %d", i), "SERVER"))
	}
	check("many", chainVias(nl, append(append([]chainServer{}, many...), nl), chainRules(listJSON("chainVia", "Обход*"))), many[:6]...)
	// One of them is not sent through the others, and a white-list server needs no bypass.
	check("one of them", chainVias(nl, named, chainRules(listJSON("chainVia", "Автовыбор Wi-Fi", "Нидерланды"))))
	check("through a home server", chainVias(wifiAuto, named, chainRules(listJSON("chainVia", "Нидерланды"))), nl)
	check("a bypass, listed", chainVias(bypass, named, listed))
	// An empty list: nothing to go through, for anyone.
	check("an empty list", chainVias(nl, named, chainRules(listJSON("chainVia"))))
}

func TestANameInTheApisListIsTheServersNameWithoutItsEmoji(t *testing.T) {
	france := "🇫🇷 Франция⚡️🤖"
	lteAuto := "🇷🇺 Автовыбор LTE 🎲"
	bypass := "🇷🇺🦊 Все операторы ⚡️ (-Йота)"
	cases := []struct {
		remarks, name string
		want          bool
	}{
		{france, "Франция", true},
		{france, " франция ", true},
		{france, "🇫🇷 Франция", true},
		// Copied from the panel as it is, with or without the invisible variation selectors.
		{france, "🇫🇷 Франция⚡️🤖", true},
		{france, "🇫🇷 Франция⚡🤖", true},
		// Another flag is another server; the other servers of the country are named in full.
		{france, "🇵🇱 Франция", false},
		{"🇫🇷 Франция #2 ⚡️🤖", "Франция", false},
		{"🇫🇷 Франция⚡️🤖 (МТС)", "Франция", false},
		{"🇫🇷 Франция #2 ⚡️🤖", "Франция #2", true},
		{"🇫🇷 Франция⚡️🤖 (МТС)", "Франция (МТС)", true},
		// "*" for anything.
		{"🇫🇷 Франция #2 ⚡️🤖", "Франция*", true},
		{france, "франция*", true},
		{france, "*", true},
		{"🇵🇱 Польша #2 ⚡️", "Франция*", false},
		{"🇵🇱 Польша #2 ⚡️", "* #2", true},
		// The emoji tell apart what reads the same; alone they go with any text.
		{lteAuto, "Автовыбор LTE", true},
		{lteAuto, "🇷🇺 Автовыбор LTE", true},
		{lteAuto, "🇪🇺 Автовыбор LTE", false},
		{bypass, "🇷🇺🦊", true},
		{bypass, "🇪🇺🦊", false},
		// Nothing is nobody's name.
		{france, "", false},
		{france, "  ", false},
	}
	for _, c := range cases {
		if got := serverNamed(c.remarks, c.name); got != c.want {
			t.Errorf("serverNamed(%q, %q) = %v", c.remarks, c.name, got)
		}
	}
}

func TestAChainedHomeServerStaysWhenWhiteListsComeOn(t *testing.T) {
	servers := `[{"key":"wifi","remarks":"🇪🇺 Автовыбор Wi-Fi 🎲","kind":"AUTO"},{"key":"lte","remarks":"🇷🇺 Автовыбор LTE 🎲","kind":"AUTO"},
	  {"key":"nl","remarks":"🇳🇱 Нидерланды ⚡","kind":"SERVER"}]`
	if got := WhitelistTarget("ALL_OK", "WHITELIST", "nl", servers, "", "", "", true); got != "" {
		t.Errorf("a chained server moved to %q", got)
	}
	if got := WhitelistTarget("ALL_OK", "WHITELIST", "nl", servers, "", "", "", false); got != "lte" {
		t.Errorf("a plain server moved to %q", got)
	}
}
