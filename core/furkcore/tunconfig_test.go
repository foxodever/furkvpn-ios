package furkcore

import (
	"encoding/json"
	"reflect"
	"strings"
	"testing"
)

const tunnelTemplate = `
{"remarks":"x","remnawave":{"id":1},"inbounds":[{"tag":"socks","protocol":"socks","port":10808,"sniffing":{"enabled":true}}],
 "outbounds":[{"tag":"proxy","protocol":"vless","settings":{"vnext":[{"address":"a.net","port":443}]}},{"tag":"direct","protocol":"freedom"}],
 "routing":{"rules":[{"type":"field","domain":["keyword:yandex"],"outboundTag":"direct"}]},
 "dns":{"servers":["77.88.8.8"],"queryStrategy":"UseIP"}}`

func buildTunnel(t *testing.T, raw, options string) map[string]any {
	t.Helper()
	out, err := BuildTunnelConfig(raw, options)
	if err != nil {
		t.Fatal(err)
	}
	var cfg map[string]any
	if err := json.Unmarshal([]byte(out), &cfg); err != nil {
		t.Fatal(err)
	}
	return cfg
}

func rulesOf(cfg map[string]any) []map[string]any {
	var rules []map[string]any
	for _, r := range asMap(cfg["routing"])["rules"].([]any) {
		rules = append(rules, r.(map[string]any))
	}
	return rules
}

func TestTunInboundDNSHijackAndNoAccessLog(t *testing.T) {
	out, err := BuildTunnelConfig(tunnelTemplate, `{"routing":{"enabled":false}}`)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out, `"port":443`) || strings.Contains(out, `443.0`) {
		t.Errorf("numbers changed: %s", out)
	}
	cfg := buildTunnel(t, tunnelTemplate, `{"routing":{"enabled":false}}`)
	inbounds := cfg["inbounds"].([]any)
	tun := asMap(inbounds[0])
	if len(inbounds) != 1 || tun["tag"] != "tun-in" || tun["protocol"] != "tun" || asMap(tun["settings"])["mtu"] != 1500.0 {
		t.Errorf("inbounds = %v", inbounds)
	}
	// The template's sniffing is kept.
	if !reflect.DeepEqual(tun["sniffing"], map[string]any{"enabled": true}) {
		t.Errorf("sniffing = %v", tun["sniffing"])
	}
	rules := rulesOf(cfg)
	if rules[0]["outboundTag"] != "dns-out" || rules[0]["port"] != "53" || len(rules) != 2 {
		t.Errorf("rules = %v", rules)
	}
	if asMap(cfg["dns"])["queryStrategy"] != "UseIPv4" || asMap(cfg["log"])["access"] != "none" || asMap(cfg["log"])["loglevel"] != "error" {
		t.Errorf("dns/log = %v %v", cfg["dns"], cfg["log"])
	}
	if _, ok := cfg["remarks"]; ok {
		t.Error("remarks kept")
	}
	if _, ok := cfg["remnawave"]; ok {
		t.Error("remnawave kept")
	}
	system := asMap(asMap(cfg["policy"])["system"])
	if system["statsInboundUplink"] != true || system["statsInboundDownlink"] != true || cfg["stats"] == nil {
		t.Errorf("stats = %v %v", cfg["stats"], cfg["policy"])
	}
	if !hasOutboundTag(cfg["outbounds"].([]any), "dns-out") {
		t.Error("no dns-out")
	}
}

func TestDefaultOptionsSendTheLocalNetworkDirectly(t *testing.T) {
	cfg := buildTunnel(t, tunnelTemplate, "")
	rules := rulesOf(cfg)
	if len(rules) != 3 || rules[1]["outboundTag"] != "direct" || !strings.Contains(asString(rules[1]["ip"]), "192.168.0.0/16") {
		t.Errorf("rules = %v", rules)
	}
}

func asString(v any) string {
	b, _ := json.Marshal(v)
	return string(b)
}

func TestUserRulesGoBeforeServerRulesAndUseTheBalancer(t *testing.T) {
	auto := `
	{"outbounds":[{"tag":"proxy-1","protocol":"vless"},{"tag":"direct","protocol":"freedom"},{"tag":"block","protocol":"blackhole"}],
	 "routing":{"rules":[{"type":"field","protocol":["bittorrent"],"outboundTag":"direct"},
	                     {"type":"field","network":"tcp,udp","balancerTag":"Super_Balancer"}],
	            "balancers":[{"tag":"Super_Balancer","selector":["proxy"]}]}}`
	withDot := rulesOf(buildTunnel(t, auto, `{"routing":{"direct":["domain:.com","keyword:yandex"]}}`))
	if got := asString(withDot[1]["domain"]); withDot[1]["outboundTag"] != "direct" || got != `["domain:com","keyword:yandex"]` {
		t.Errorf("direct rule = %v", withDot[1])
	}

	rules := rulesOf(buildTunnel(t, auto, `{"routing":{"enabled":true,"lanDirect":true,"ruDirect":false,
	  "direct":["domain:sber.ru"],"proxy":["domain:yandex.ru"],"block":["domain:ads.example","1.2.3.4"]}}`))
	// dns hijack, block (domain, ip), direct (domain, LAN ip), proxy, then the panel's rules
	want := []string{"dns-out", "block", "block", "direct", "direct"}
	for i, tag := range want {
		if rules[i]["outboundTag"] != tag {
			t.Errorf("rule %d = %v, want %s", i, rules[i], tag)
		}
	}
	if !strings.Contains(asString(rules[4]["ip"]), "192.168.0.0/16") {
		t.Errorf("LAN rule = %v", rules[4])
	}
	if rules[5]["balancerTag"] != "Super_Balancer" || asString(rules[5]["domain"]) != `["domain:yandex.ru"]` {
		t.Errorf("proxy rule = %v", rules[5])
	}
	if asString(rules[6]["protocol"]) != `["bittorrent"]` {
		t.Errorf("panel rule = %v", rules[6])
	}

	// Without such outbounds in the template, the rules get their own.
	cfg := buildTunnel(t, `{"outbounds":[{"tag":"proxy","protocol":"vless"}]}`, `{"routing":{"lanDirect":false,"ruDirect":true,"block":["x.org"]}}`)
	rules = rulesOf(cfg)
	if rules[1]["outboundTag"] != "user-block" || rules[2]["outboundTag"] != "user-direct" || asString(rules[2]["domain"]) != `["domain:ru","domain:xn--p1ai","domain:su"]` {
		t.Errorf("rules = %v", rules)
	}
	outbounds := cfg["outbounds"].([]any)
	if !hasOutboundTag(outbounds, "user-block") || !hasOutboundTag(outbounds, "user-direct") {
		t.Errorf("outbounds = %v", outbounds)
	}
}

// The rules that leave QUIC without an answer.
func heldRules(rules []map[string]any) []map[string]any {
	var held []map[string]any
	for _, rule := range rules {
		if rule["outboundTag"] == quicSinkTag {
			held = append(held, rule)
		}
	}
	return held
}

func TestQuicOfASiteIsHeldWhenItsOwnServerRefusesIt(t *testing.T) {
	server := func(outbounds string, routing string) string {
		if routing == "" {
			routing = "{}"
		}
		return `{"outbounds":[` + outbounds + `,{"tag":"direct","protocol":"freedom"}],"routing":` + routing + `}`
	}
	vless := func(tag, flow string) string {
		if flow != "" {
			flow = `,"flow":"` + flow + `"`
		}
		return `{"tag":"` + tag + `","protocol":"vless","settings":{"vnext":[{"address":"pl.example","port":443,
		  "users":[{"id":"5783a3e7-e373-51cd-8642-c83782b807c5","encryption":"none"` + flow + `}]}]},
		  "streamSettings":{"network":"tcp","security":"tls"}}`
	}
	const hysteria = `{"tag":"proxy","protocol":"hysteria","settings":{"address":"pl.example","port":443,"version":2},
	  "streamSettings":{"network":"hysteria","hysteriaSettings":{"version":2,"auth":"secret"},"security":"tls","tlsSettings":{"serverName":"pl.example","alpn":["h3"]}}}`
	const balanced = `{"rules":[{"type":"field","network":"tcp,udp","balancerTag":"Home_Balancer"}],
	  "balancers":[{"tag":"Home_Balancer","selector":["proxy"],"fallbackTag":"spare"}]}`
	build := func(own string, valid bool, more map[string]any) map[string]any {
		t.Helper()
		options := map[string]any{
			"routing": map[string]any{
				"lanDirect": false, "proxy": []string{"domain:ipiz.net", "9.9.9.9", "domain:plain.com"},
				"proxyServers": map[string]string{"domain:ipiz.net": "pl#1", "9.9.9.9": "pl#1"},
				"block":        []string{"domain:ads.example"},
			},
			"routeServers": map[string]string{"pl#1": own},
		}
		for k, v := range more {
			options[k] = v
		}
		optionsJSON, _ := json.Marshal(options)
		built, err := BuildTunnelConfig(homeConfig, string(optionsJSON))
		if err != nil {
			t.Fatal(err)
		}
		// The servers written in full are ones the core takes; the short ones are only looked at here.
		if valid {
			if err := ValidateConfig(built); err != nil {
				t.Fatal(err)
			}
		}
		return mustParse(t, built)
	}
	rules := func(own string, valid bool) []map[string]any {
		t.Helper()
		return rulesOf(build(own, valid, nil))
	}
	held := func(own string) int {
		t.Helper()
		return len(heldRules(rules(own, false)))
	}
	expect := func(what string, got, want int) {
		t.Helper()
		if got != want {
			t.Errorf("%s: %d rules hold QUIC, want %d", what, got, want)
		}
	}

	// VLESS with Vision ends UDP to port 443 as soon as it gets it: the site's QUIC is held before its rule.
	vision := rules(server(vless("proxy", "xtls-rprx-vision"), ""), true)
	sinks := heldRules(vision)
	if len(sinks) != 1 || asString(sinks[0]["domain"]) != `["domain:ipiz.net"]` || sinks[0]["network"] != "udp" || sinks[0]["port"] != "443" {
		t.Fatalf("held = %v", sinks)
	}
	plain := 0
	for i, rule := range vision {
		if rule["outboundTag"] == quicSinkTag {
			next := vision[i+1]
			if next["outboundTag"] != "xroute1-proxy" || asString(next["domain"]) != `["domain:ipiz.net"]` {
				t.Errorf("after the held QUIC: %v", next)
			}
			if after := vision[i+2]; after["outboundTag"] != "xroute1-proxy" || asString(after["ip"]) != `["9.9.9.9"]` {
				t.Errorf("the address of the same server: %v", after)
			}
		}
		// The address with the connected server: as before, its packets have nowhere else to go.
		if strings.Contains(asString(rule["domain"]), "plain.com") {
			plain++
		}
	}
	if plain != 1 {
		t.Errorf("%d rules for the address of the connected server", plain)
	}

	// Held by a DNS outbound that answers nothing and asks nobody, for half a minute after the last packet.
	cfg := build(server(vless("proxy", "xtls-rprx-vision"), ""), true, nil)
	sink := outboundByTag(t, cfg, quicSinkTag)
	settings := asMap(sink["settings"])
	if sink["protocol"] != "dns" || asString(settings["rules"]) != `[{"action":"drop"}]` {
		t.Errorf("sink = %v", sink)
	}
	level := asMap(asMap(asMap(cfg["policy"])["levels"])[stringOf(settings["userLevel"])])
	if stringOf(level["connIdle"]) != "30" {
		t.Errorf("the sink's level = %v of %v", level, cfg["policy"])
	}
	// The phone's DNS still goes to the DNS outbound, not here.
	if first := rulesOf(cfg)[0]; first["port"] != "53" || first["outboundTag"] != "dns-out" {
		t.Errorf("the DNS rule = %v", first)
	}
	// The core takes it bound to the phone's interface and in compatibility mode too; the QUIC stays held there.
	for _, more := range []map[string]any{{"interface": "en0"}, {"noDirect": true}} {
		if held := heldRules(rulesOf(build(server(vless("proxy", "xtls-rprx-vision"), ""), true, more))); len(held) != 1 {
			t.Errorf("%v: held = %v", more, held)
		}
	}
	// The panel's own policy levels stay.
	withLevels := strings.Replace(homeConfig, `"routing": {`, `"policy": {"levels": {"0": {"connIdle": 120}}}, "routing": {`, 1)
	leveled, err := BuildTunnelConfig(withLevels, `{"routing":{"proxy":["domain:ipiz.net"],"proxyServers":{"domain:ipiz.net":"pl#1"}},"routeServers":{"pl#1":`+
		asString(server(vless("proxy", "xtls-rprx-vision"), ""))+`}}`)
	if err != nil {
		t.Fatal(err)
	}
	levels := asMap(asMap(mustParse(t, leveled)["policy"])["levels"])
	if stringOf(asMap(levels["0"])["connIdle"]) != "120" || levels["443"] == nil {
		t.Errorf("levels = %v", levels)
	}
	// Nothing of this without a reason for it: a blocked site is held by "blackhole" itself, and with the
	// connected server a site's repeats have nowhere else to go.
	bare, err := BuildTunnelConfig(homeConfig, `{"routing":{"proxy":["domain:a.com"],"direct":["domain:b.com"],"block":["domain:ads.example","1.2.3.4"]}}`)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(bare, quicSinkTag) || asMap(mustParse(t, bare)["policy"])["levels"] != nil {
		t.Errorf("a sink nobody needs: %s", bare)
	}

	// The same in the newer, flat way to write a VLESS server.
	expect("flat vless", held(server(`{"tag":"proxy","protocol":"vless","settings":{"address":"pl.example","port":443,"flow":"xtls-rprx-vision"}}`, "")), 1)
	// Servers that carry QUIC get it.
	expect("hysteria", len(heldRules(rules(server(hysteria, ""), true))), 0)
	expect("vless without a flow", len(heldRules(rules(server(vless("proxy", ""), ""), true))), 0)
	expect("vision that lets UDP 443 by", len(heldRules(rules(server(vless("proxy", "xtls-rprx-vision-udp443"), ""), true))), 0)
	// Mux ends it too, unless it is told to let it by.
	expect("mux", held(server(`{"tag":"proxy","protocol":"vmess","mux":{"enabled":true}}`, "")), 1)
	expect("mux that skips", held(server(`{"tag":"proxy","protocol":"vmess","mux":{"enabled":true,"xudpProxyUDP443":"skip"}}`, "")), 0)
	expect("mux off", held(server(`{"tag":"proxy","protocol":"vmess","mux":{"enabled":false}}`, "")), 0)
	// An HTTP proxy takes no UDP at all.
	expect("http", held(server(`{"tag":"proxy","protocol":"http"}`, "")), 1)

	// A balancer: one server of its choice that refuses is enough, its fallback as well; others' servers don't count.
	expect("a balancer's server", held(server(hysteria+","+vless("proxy-2", "xtls-rprx-vision"), balanced)), 1)
	expect("a balancer's fallback", held(server(hysteria+","+vless("spare", "xtls-rprx-vision"), balanced)), 1)
	expect("not the balancer's", held(server(hysteria+","+vless("other", "xtls-rprx-vision"), balanced)), 0)
	auto := rules(server(hysteria+","+vless("proxy-2", "xtls-rprx-vision"), balanced), true)
	found := false
	for _, rule := range auto {
		if strings.Contains(asString(rule["domain"]), "ipiz.net") && rule["balancerTag"] != nil {
			found = rule["balancerTag"] == "xroute1-Home_Balancer"
		}
	}
	if !found {
		t.Errorf("the auto-select's rule: %v", auto)
	}
	// The connected server's own Vision doesn't make the site's server refuse.
	connected := strings.Replace(homeConfig, `"encryption": "none"`, `"encryption": "none", "flow": "xtls-rprx-vision"`, -1)
	options := `{"routing":{"proxy":["domain:ipiz.net"],"proxyServers":{"domain:ipiz.net":"pl#1"}},"routeServers":{"pl#1":` + asString(server(hysteria, "")) + `}}`
	if strings.Contains(asString(buildTunnel(t, connected, options)), quicSinkTag) {
		t.Error("QUIC held for a server that carries it, because the connected one doesn't")
	}
}

func TestFallbackIsTheServerThatWasBestAMomentAgo(t *testing.T) {
	auto := `
	{"outbounds":[{"tag":"proxy","protocol":"vless"},{"tag":"proxy-2","protocol":"vless"},{"tag":"direct","protocol":"freedom"}],
	 "routing":{"rules":[{"type":"field","network":"tcp,udp","balancerTag":"Super_Balancer"}],
	            "balancers":[{"tag":"Super_Balancer","selector":["proxy"],"fallbackTag":"proxy"},
	                         {"tag":"Other","selector":["eu-"]}]}}`
	balancers := func(fallback string) []any {
		cfg := buildTunnel(t, auto, `{"fallback":"`+fallback+`"}`)
		return asMap(cfg["routing"])["balancers"].([]any)
	}
	patched := balancers("proxy-2")
	if asMap(patched[0])["fallbackTag"] != "proxy-2" {
		t.Errorf("patched = %v", patched)
	}
	// Not one of that balancer's servers.
	if _, ok := asMap(patched[1])["fallbackTag"]; ok {
		t.Errorf("other balancer = %v", patched[1])
	}
	for _, fb := range []string{"gone", ""} {
		if got := asMap(balancers(fb)[0])["fallbackTag"]; got != "proxy" {
			t.Errorf("fallback %q: %v", fb, got)
		}
	}
}

func TestDNSGoesOverTCPSoEachQueryPicksALiveServer(t *testing.T) {
	template := `
	{"outbounds":[{"tag":"proxy","protocol":"vless"}],
	 "dns":{"servers":["9.9.9.9","2606:4700:4700::1111",{"address":"77.88.8.8","port":5353,"domains":["domain:ru"]},
	                   "localhost","https://dns.google/dns-query","tcp://1.1.1.1"]}}`
	dns := asMap(buildTunnel(t, template, "")["dns"])
	servers := dns["servers"].([]any)
	if servers[0] != "tcp://9.9.9.9:53" || servers[1] != "tcp://[2606:4700:4700::1111]:53" {
		t.Errorf("servers = %v", servers)
	}
	withDomains := asMap(servers[2])
	if _, port := withDomains["port"]; withDomains["address"] != "tcp://77.88.8.8:5353" || port || asString(withDomains["domains"]) != `["domain:ru"]` {
		t.Errorf("server with domains = %v", withDomains)
	}
	if asString(servers[3:]) != `["localhost","https://dns.google/dns-query","tcp://1.1.1.1"]` {
		t.Errorf("others = %v", servers[3:])
	}
	if dns["serveStale"] != true || dns["queryStrategy"] != "UseIPv4" {
		t.Errorf("dns = %v", dns)
	}
	// No dns section: public resolvers.
	dns = asMap(buildTunnel(t, `{"outbounds":[{"tag":"proxy","protocol":"vless"}]}`, "")["dns"])
	if asString(dns["servers"]) != `["tcp://1.1.1.1:53","tcp://8.8.8.8:53"]` {
		t.Errorf("default dns = %v", dns)
	}
	// A dns section with hosts only: the same, and the hosts stay.
	dns = asMap(buildTunnel(t, `{"outbounds":[{"tag":"proxy","protocol":"vless"}],"dns":{"hosts":{"a.example":"1.2.3.4"}}}`, "")["dns"])
	if asString(dns["servers"]) != `["tcp://1.1.1.1:53","tcp://8.8.8.8:53"]` || dns["hosts"] == nil {
		t.Errorf("dns with hosts only = %v", dns)
	}
}

func TestTunnelConfigStarts(t *testing.T) {
	// What BuildTunnelConfig makes must be a config Xray accepts (the TUN itself is not opened here).
	auto := `{"remarks":"🇪🇺 Автовыбор",
	 "outbounds":[{"tag":"proxy","protocol":"vless","settings":{"vnext":[{"address":"a.net","port":443,"users":[{"id":"6a3e1e1e-0000-4000-8000-000000000000","encryption":"none"}]}]},"streamSettings":{"network":"tcp","security":"tls","tlsSettings":{"serverName":"a.net"}}},
	              {"tag":"direct","protocol":"freedom"},{"tag":"block","protocol":"blackhole"}],
	 "routing":{"rules":[{"type":"field","network":"tcp,udp","balancerTag":"auto"}],
	            "balancers":[{"tag":"auto","selector":["proxy"],"strategy":{"type":"leastPing"}}]},
	 "burstObservatory":{"subjectSelector":["proxy"],"pingConfig":{"destination":"https://www.gstatic.com/generate_204","interval":"1m","sampling":1,"timeout":"3s"}},
	 "dns":{"servers":[{"address":"77.88.8.8","domains":["full:a.net"]},"https://8.8.8.8/dns-query"]}}`
	out, err := BuildTunnelConfig(auto, `{"routing":{"ruDirect":true,"block":["ads.example","regexp:^x"],"proxy":["1.2.3.0/24","keyword:tg"]},"fallback":"proxy"}`)
	if err != nil {
		t.Fatal(err)
	}
	if err := ValidateConfig(out); err != nil {
		t.Fatal(err)
	}
}

func TestTunnelBoundToThePhonesInterface(t *testing.T) {
	raw := `{"outbounds":[{"tag":"proxy","protocol":"vless","settings":{"vnext":[{"address":"1.2.3.4","port":443,
	  "users":[{"id":"27848739-7e62-4138-9fd3-098a63964b6b","encryption":"none"}]}]},
	  "streamSettings":{"security":"tls","tlsSettings":{"serverName":"x.example"}}},
	  {"tag":"direct","protocol":"freedom"}]}`
	out, err := BuildTunnelConfig(raw, `{"interface":"pdp_ip0"}`)
	if err != nil {
		t.Fatal(err)
	}
	cfg := mustParse(t, out)
	tun := asMap(asMap(cfg["inbounds"].([]any)[0])["settings"])
	if tun["autoOutboundsInterface"] != "pdp_ip0" {
		t.Errorf("tun settings = %v", tun)
	}
	for _, o := range cfg["outbounds"].([]any) {
		if got := asMap(asMap(asMap(o)["streamSettings"])["sockopt"])["interface"]; got != "pdp_ip0" {
			t.Errorf("%v: interface %v", asMap(o)["tag"], got)
		}
	}
	if err := ValidateConfig(out); err != nil {
		t.Errorf("Xray refuses it: %v", err)
	}
	plain, _ := BuildTunnelConfig(raw, `{}`)
	if strings.Contains(plain, "autoOutboundsInterface") || strings.Contains(plain, `"interface"`) {
		t.Error("bound without an interface")
	}
}
