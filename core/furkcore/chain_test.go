package furkcore

import (
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"reflect"
	"strconv"
	"strings"
	"sync"
	"testing"

	"github.com/xtls/xray-core/core"
)

// A home server with a reserve and the template's "fragment", as the subscription has them.
const homeConfig = `{
  "remarks": "🇫🇷 Франция⚡️🤖",
  "outbounds": [
    {"tag": "proxy", "protocol": "vless", "settings": {"vnext": [{"address": "fr.example.com", "port": 443, "users": [{"id": "5783a3e7-e373-51cd-8642-c83782b807c5", "encryption": "none"}]}]},
     "streamSettings": {"network": "tcp", "security": "tls", "sockopt": {"dialerProxy": "fragment"}}},
    {"tag": "proxy-2", "protocol": "vless", "settings": {"vnext": [{"address": "fr2.example.com", "port": 443, "users": [{"id": "5783a3e7-e373-51cd-8642-c83782b807c5", "encryption": "none"}]}]},
     "streamSettings": {"network": "tcp", "security": "tls"}},
    {"tag": "proxy-udp", "protocol": "hysteria", "settings": {"address": "fr3.example.com", "port": 443, "version": 2},
     "streamSettings": {"network": "hysteria", "hysteriaSettings": {"version": 2, "auth": "secret"}, "security": "tls",
                        "tlsSettings": {"serverName": "fr3.example.com", "alpn": ["h3"]}}},
    {"tag": "direct", "protocol": "freedom"},
    {"tag": "block", "protocol": "blackhole"},
    {"tag": "fragment", "protocol": "freedom", "settings": {"fragment": {"packets": "tlshello", "length": "100-200", "interval": "10-20"}}}
  ],
  "routing": {
    "balancers": [{"tag": "balancer", "selector": ["proxy"], "fallbackTag": "proxy"}],
    "rules": [{"type": "field", "protocol": ["bittorrent"], "outboundTag": "direct"},
              {"type": "field", "network": "tcp,udp", "balancerTag": "balancer"}]
  },
  "burstObservatory": {"subjectSelector": ["proxy"], "pingConfig": {"destination": "https://www.gstatic.com/generate_204", "interval": "30s"}}
}`

// An auto-select for white lists.
const lteConfig = `{
  "remarks": "🇪🇺 Автовыбор LTE 🎲🤖",
  "outbounds": [
    {"tag": "proxy", "protocol": "vless", "settings": {"vnext": [{"address": "lte1.example.com", "port": 443, "users": [{"id": "5783a3e7-e373-51cd-8642-c83782b807c5", "encryption": "none"}]}]},
     "streamSettings": {"network": "xhttp", "security": "tls"}},
    {"tag": "proxy-2", "protocol": "vless", "settings": {"vnext": [{"address": "lte2.example.com", "port": 443, "users": [{"id": "5783a3e7-e373-51cd-8642-c83782b807c5", "encryption": "none"}]}]},
     "streamSettings": {"network": "ws", "security": "tls", "sockopt": {"dialerProxy": "fragment"}}},
    {"tag": "direct", "protocol": "freedom"},
    {"tag": "fragment", "protocol": "freedom"}
  ],
  "routing": {
    "balancers": [{"tag": "balancer", "selector": ["proxy"], "fallbackTag": "proxy-2",
                   "strategy": {"type": "leastLoad", "settings": {"costs": [
                     {"regexp": true, "match": "^proxy-2$|^proxy[^-]", "value": 2}, {"match": "proxy", "value": 1}]}}}],
    "rules": [{"type": "field", "network": "tcp,udp", "balancerTag": "balancer"}]
  },
  "burstObservatory": {"subjectSelector": ["proxy"], "pingConfig": {"destination": "https://www.gstatic.com/generate_204"}}
}`

// One bypass server.
const bypassConfig = `{
  "remarks": "🇷🇺🦊 Все операторы 🤖",
  "outbounds": [
    {"tag": "proxy", "protocol": "vless", "settings": {"vnext": [{"address": "bypass.example.com", "port": 443, "users": [{"id": "5783a3e7-e373-51cd-8642-c83782b807c5", "encryption": "none"}]}]},
     "streamSettings": {"network": "ws", "security": "tls"}},
    {"tag": "direct", "protocol": "freedom"}
  ],
  "routing": {"rules": [{"type": "field", "network": "tcp,udp", "outboundTag": "proxy"}]}
}`

func outboundByTag(t *testing.T, cfg map[string]any, tag string) map[string]any {
	t.Helper()
	list, _ := cfg["outbounds"].([]any)
	for _, o := range list {
		if ob := asMap(o); stringOf(ob["tag"]) == tag {
			return ob
		}
	}
	t.Fatalf("no outbound %q among %v", tag, outboundTags(cfg))
	return nil
}

func outboundTags(cfg map[string]any) []string {
	var tags []string
	list, _ := cfg["outbounds"].([]any)
	for _, o := range list {
		tags = append(tags, stringOf(asMap(o)["tag"]))
	}
	return tags
}

func TestChainConfigThroughOneServer(t *testing.T) {
	chained := ChainConfig(homeConfig, bypassConfig)
	if chained == "" {
		t.Fatal("nothing chained")
	}
	cfg := mustParse(t, chained)
	// The servers the phone connects to itself go through the bypass, instead of "fragment" where it was.
	for _, tag := range []string{"proxy", "proxy-2"} {
		if d := dialerOf(outboundByTag(t, cfg, tag)); d != "xchain-proxy" {
			t.Errorf("%s dials through %q", tag, d)
		}
	}
	// Hysteria can't be sent through another server.
	if d := dialerOf(outboundByTag(t, cfg, "proxy-udp")); d != "" {
		t.Errorf("hysteria dials through %q", d)
	}
	// As they were, for the looks: with the template's fragment and without it.
	if d := dialerOf(outboundByTag(t, cfg, "xdirect-proxy")); d != "fragment" {
		t.Errorf("xdirect-proxy dials through %q", d)
	}
	if d := dialerOf(outboundByTag(t, cfg, "xdirect-proxy-2")); d != "" {
		t.Errorf("xdirect-proxy-2 dials through %q", d)
	}
	if address := addressOf(outboundByTag(t, cfg, "xchain-proxy")); address != "bypass.example.com" {
		t.Errorf("the bypass is at %q", address)
	}
	// One server needs no loopback and no rule; the template's rules stay.
	for _, tag := range outboundTags(cfg) {
		if strings.HasPrefix(tag, chainLoopTag) {
			t.Errorf("a loopback for one server: %s", tag)
		}
	}
	rules, _ := asMap(cfg["routing"])["rules"].([]any)
	if len(rules) != 2 {
		t.Errorf("rules: %v", rules)
	}
	if !reflect.DeepEqual(chainProbeTags(cfg, false), []string{"proxy", "proxy-2"}) || !reflect.DeepEqual(chainProbeTags(cfg, true), []string{"xdirect-proxy", "xdirect-proxy-2"}) {
		t.Errorf("looks through %v and, direct, %v", chainProbeTags(cfg, false), chainProbeTags(cfg, true))
	}
	// Not chained, both looks go the same way.
	plain := mustParse(t, homeConfig)
	if !reflect.DeepEqual(chainProbeTags(plain, true), []string{"proxy", "proxy-2"}) || !reflect.DeepEqual(chainProbeTags(plain, false), []string{"proxy", "proxy-2"}) {
		t.Errorf("looks at a plain config: %v, %v", chainProbeTags(plain, true), chainProbeTags(plain, false))
	}
}

func TestChainConfigThroughAutoSelect(t *testing.T) {
	chained := ChainConfig(homeConfig, lteConfig)
	if chained == "" {
		t.Fatal("nothing chained")
	}
	cfg := mustParse(t, chained)
	for _, tag := range []string{"proxy", "proxy-2"} {
		if d := dialerOf(outboundByTag(t, cfg, tag)); d != "xloop" {
			t.Errorf("%s dials through %q", tag, d)
		}
	}
	loop := outboundByTag(t, cfg, "xloop")
	if stringOf(loop["protocol"]) != "loopback" || stringOf(asMap(loop["settings"])["inboundTag"]) != "xloop-in" {
		t.Errorf("loopback: %v", loop)
	}
	// The bypass's servers keep what they connect through, under its new name.
	if d := dialerOf(outboundByTag(t, cfg, "xchain-proxy-2")); d != "xchain-fragment" {
		t.Errorf("xchain-proxy-2 dials through %q", d)
	}
	outboundByTag(t, cfg, "xchain-fragment")
	routing := asMap(cfg["routing"])
	rules, _ := routing["rules"].([]any)
	first := asMap(rules[0])
	if !isLoopRule(first) || stringOf(first["balancerTag"]) != "xchain-balancer" {
		t.Errorf("the first rule: %v", first)
	}
	balancers, _ := routing["balancers"].([]any)
	if len(balancers) != 2 {
		t.Fatalf("balancers: %v", balancers)
	}
	moved := asMap(balancers[1])
	if stringOf(moved["tag"]) != "xchain-balancer" || !reflect.DeepEqual(moved["selector"], []any{"xchain-proxy"}) || stringOf(moved["fallbackTag"]) != "xchain-proxy-2" {
		t.Errorf("the bypass's balancer: %v", moved)
	}
	costs, _ := asMap(asMap(moved["strategy"])["settings"])["costs"].([]any)
	if got := stringOf(asMap(costs[0])["match"]); got != "^xchain-proxy-2$|^xchain-proxy[^-]" {
		t.Errorf("an anchored cost: %q", got)
	}
	if got := stringOf(asMap(costs[1])["match"]); got != "proxy" {
		t.Errorf("a plain cost: %q", got)
	}
	// The home server's own balancer is as it was.
	if own := asMap(balancers[0]); !reflect.DeepEqual(own["selector"], []any{"proxy"}) {
		t.Errorf("the home balancer: %v", own)
	}
	if got := asMap(cfg["burstObservatory"])["subjectSelector"]; !reflect.DeepEqual(got, []any{"proxy", "xchain-proxy"}) {
		t.Errorf("checked servers: %v", got)
	}
	if !reflect.DeepEqual(chainProbeTags(cfg, false), []string{"proxy", "proxy-2"}) || !reflect.DeepEqual(chainProbeTags(cfg, true), []string{"xdirect-proxy", "xdirect-proxy-2"}) {
		t.Errorf("looks through %v and, direct, %v", chainProbeTags(cfg, false), chainProbeTags(cfg, true))
	}
	// The source configs are not touched: a second chain of the same texts is the same.
	if again := ChainConfig(homeConfig, lteConfig); again != chained {
		t.Error("the second chain differs")
	}
}

func TestChainConfigNothingToChain(t *testing.T) {
	hysteria := `{"outbounds": [{"tag": "proxy", "protocol": "hysteria", "settings": {"address": "h.example.com", "port": 443}}]}`
	if ChainConfig(hysteria, bypassConfig) != "" || Chainable(hysteria) {
		t.Error("hysteria chained")
	}
	separator := `{"outbounds": [{"tag": "proxy", "protocol": "vless", "settings": {"vnext": [{"address": "0.0.0.0", "port": 1, "users": [{"id": "5783a3e7-e373-51cd-8642-c83782b807c5", "encryption": "none"}]}]}}]}`
	if ChainConfig(separator, bypassConfig) != "" {
		t.Error("a separator chained")
	}
	if ChainConfig(homeConfig, `{"outbounds": [{"tag": "direct", "protocol": "freedom"}]}`) != "" {
		t.Error("chained through a config without a server")
	}
	if !Chainable(homeConfig) || Chainable("not json") {
		t.Error("Chainable")
	}
}

func TestTunnelConfigKeepsTheChainRuleFirst(t *testing.T) {
	routing := `{"logLevel": "error", "routing": {"enabled": true, "direct": ["domain:example.org"], "proxy": ["domain:site.com"]}}`
	built, err := BuildTunnelConfig(ChainConfig(homeConfig, lteConfig), routing)
	if err != nil {
		t.Fatal(err)
	}
	if err := ValidateConfig(built); err != nil {
		t.Fatal(err)
	}
	cfg := mustParse(t, built)
	rules, _ := asMap(cfg["routing"])["rules"].([]any)
	if !isLoopRule(rules[0]) {
		t.Errorf("the first rule: %v", rules[0])
	}
	if stringOf(asMap(rules[1])["port"]) != "53" {
		t.Errorf("the second rule: %v", rules[1])
	}
	// «Через VPN» is the home server's own route, not the bypass's.
	found := false
	for _, r := range rules {
		if rm := asMap(r); reflect.DeepEqual(rm["domain"], []any{"domain:site.com"}) {
			found = stringOf(rm["balancerTag"]) == "balancer"
		}
	}
	if !found {
		t.Errorf("no rule for «Через VPN» to the home balancer: %v", rules)
	}
}

func TestRouteServers(t *testing.T) {
	options := map[string]any{
		"logLevel": "error",
		"routing": map[string]any{
			"enabled": true,
			"proxy":   []string{"domain:own.com", "1.2.3.4", "domain:plain.com", "domain:auto.com", "domain:gone.com"},
			"proxyServers": map[string]string{
				"domain:own.com": "bypass#1", "1.2.3.4": "bypass#1", "domain:auto.com": "lte#1", "domain:gone.com": "gone#1",
				// Not in the list any more: nothing to bring a server in for.
				"domain:removed.com": "other#1",
			},
		},
		"routeServers": map[string]string{"bypass#1": bypassConfig, "lte#1": lteConfig, "other#1": bypassConfig},
	}
	optionsJSON, _ := json.Marshal(options)
	built, err := BuildTunnelConfig(homeConfig, string(optionsJSON))
	if err != nil {
		t.Fatal(err)
	}
	if err := ValidateConfig(built); err != nil {
		t.Fatal(err)
	}
	cfg := mustParse(t, built)
	rules, _ := asMap(cfg["routing"])["rules"].([]any)
	want := map[string][2]string{
		"domain:own.com":   {"outboundTag", "xroute1-proxy"},
		"1.2.3.4":          {"outboundTag", "xroute1-proxy"},
		"domain:auto.com":  {"balancerTag", "xroute2-balancer"},
		"domain:plain.com": {"balancerTag", "balancer"},
		"domain:gone.com":  {"balancerTag", "balancer"},
	}
	got := map[string][2]string{}
	order := []string{}
	for _, r := range rules {
		rm := asMap(r)
		for _, list := range []string{"domain", "ip"} {
			entries, _ := rm[list].([]any)
			for _, e := range entries {
				entry, _ := e.(string)
				if _, mine := want[entry]; !mine {
					continue
				}
				order = append(order, entry)
				if rm["balancerTag"] != nil {
					got[entry] = [2]string{"balancerTag", stringOf(rm["balancerTag"])}
				} else {
					got[entry] = [2]string{"outboundTag", stringOf(rm["outboundTag"])}
				}
			}
		}
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("routes: %v", got)
	}
	// The addresses with a server of their own come before the rest of «Через VPN».
	if last := order[len(order)-1]; last != "domain:plain.com" && last != "domain:gone.com" {
		t.Errorf("order: %v", order)
	}
	tags := strings.Join(outboundTags(cfg), " ")
	for _, tag := range []string{"xroute1-proxy", "xroute2-proxy", "xroute2-proxy-2", "xroute2-fragment"} {
		if !strings.Contains(" "+tags+" ", " "+tag+" ") {
			t.Errorf("no %s among %s", tag, tags)
		}
	}
	if strings.Contains(tags, "xroute3") {
		t.Errorf("a server nothing goes through was brought in: %s", tags)
	}
	if got := asMap(cfg["burstObservatory"])["subjectSelector"]; !reflect.DeepEqual(got, []any{"proxy", "xroute2-proxy"}) {
		t.Errorf("checked servers: %v", got)
	}
	// Their checks don't decide about the connected server.
	checks := []serverCheck{{Tag: "proxy", Alive: true}, {Tag: "xroute2-proxy", Alive: false}}
	b, _ := json.Marshal(checks)
	var own []serverCheck
	_ = json.Unmarshal(b, &own)
	kept := own[:0]
	for _, c := range own {
		if !strings.HasPrefix(c.Tag, routePrefix) {
			kept = append(kept, c)
		}
	}
	if len(kept) != 1 || kept[0].Tag != "proxy" {
		t.Errorf("own checks: %v", kept)
	}
}

func TestRouteServersHaveALimit(t *testing.T) {
	proxy := []string{}
	servers := map[string]string{}
	chosen := map[string]string{}
	for i := 1; i <= maxRouteServers+3; i++ {
		entry, key := fmt.Sprintf("domain:site%d.com", i), fmt.Sprintf("server#%d", i)
		proxy = append(proxy, entry)
		chosen[entry] = key
		servers[key] = bypassConfig
	}
	optionsJSON, _ := json.Marshal(map[string]any{
		"routing": map[string]any{"enabled": true, "proxy": proxy, "proxyServers": chosen}, "routeServers": servers,
	})
	built, err := BuildTunnelConfig(homeConfig, string(optionsJSON))
	if err != nil {
		t.Fatal(err)
	}
	count := 0
	for _, tag := range outboundTags(mustParse(t, built)) {
		if strings.HasPrefix(tag, routePrefix) {
			count++
		}
	}
	if count != maxRouteServers {
		t.Errorf("%d servers brought in, the limit is %d", count, maxRouteServers)
	}
	if err := ValidateConfig(built); err != nil {
		t.Fatal(err)
	}
}

func TestAnchored(t *testing.T) {
	cases := map[string]string{
		"^proxy":         "^x-proxy",
		"^a$|^b":         "^x-a$|^x-b",
		"[^a]b":          "[^a]b",
		`\^proxy`:        `\^proxy`,
		"proxy":          "proxy",
		"(^proxy|^main)": "(^x-proxy|^x-main)",
	}
	for pattern, want := range cases {
		if got := anchored(pattern, "x-"); got != want {
			t.Errorf("anchored(%q) = %q, want %q", pattern, got, want)
		}
	}
}

// socksServer is a SOCKS5 server for the tests: it tells which addresses were asked through it.
type socksServer struct {
	listener net.Listener
	mu       sync.Mutex
	asked    []string
}

func newSocksServer(t *testing.T) *socksServer {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	s := &socksServer{listener: l}
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			go s.serve(conn)
		}
	}()
	t.Cleanup(func() { _ = l.Close() })
	return s
}

func (s *socksServer) port() int { return s.listener.Addr().(*net.TCPAddr).Port }

func (s *socksServer) seen() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]string(nil), s.asked...)
}

func (s *socksServer) serve(conn net.Conn) {
	defer conn.Close()
	head := make([]byte, 2)
	if _, err := io.ReadFull(conn, head); err != nil || head[0] != 5 {
		return
	}
	if _, err := io.ReadFull(conn, make([]byte, head[1])); err != nil {
		return
	}
	_, _ = conn.Write([]byte{5, 0})
	request := make([]byte, 4)
	if _, err := io.ReadFull(conn, request); err != nil || request[1] != 1 {
		return
	}
	var host string
	switch request[3] {
	case 1:
		ip := make([]byte, 4)
		_, _ = io.ReadFull(conn, ip)
		host = net.IP(ip).String()
	case 3:
		length := make([]byte, 1)
		_, _ = io.ReadFull(conn, length)
		name := make([]byte, length[0])
		_, _ = io.ReadFull(conn, name)
		host = string(name)
	case 4:
		ip := make([]byte, 16)
		_, _ = io.ReadFull(conn, ip)
		host = net.IP(ip).String()
	}
	portBytes := make([]byte, 2)
	if _, err := io.ReadFull(conn, portBytes); err != nil {
		return
	}
	address := net.JoinHostPort(host, strconv.Itoa(int(portBytes[0])<<8|int(portBytes[1])))
	s.mu.Lock()
	s.asked = append(s.asked, address)
	s.mu.Unlock()
	target, err := net.Dial("tcp", address)
	if err != nil {
		_, _ = conn.Write([]byte{5, 5, 0, 1, 0, 0, 0, 0, 0, 0})
		return
	}
	defer target.Close()
	_, _ = conn.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 0, 0})
	go func() { _, _ = io.Copy(target, conn) }()
	_, _ = io.Copy(conn, target)
}

func socksOutbound(tag string, port int) string {
	return fmt.Sprintf(`{"tag": %q, "protocol": "socks", "settings": {"servers": [{"address": "127.0.0.1", "port": %d}]}}`, tag, port)
}

// The chain on a real core: the home server is asked through the bypass — one server, then an auto-select
// (a loopback and a balancer) — and by itself through its "xdirect-" copy.
func TestChainProbeOnARunningCore(t *testing.T) {
	site := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	defer site.Close()
	siteAddress := strings.TrimPrefix(site.URL, "http://")

	for _, auto := range []bool{false, true} {
		home, via := newSocksServer(t), newSocksServer(t)
		homeAddress := "127.0.0.1:" + strconv.Itoa(home.port())
		raw := `{"log": {"loglevel": "none"}, "outbounds": [` + socksOutbound("proxy", home.port()) + `, {"tag": "direct", "protocol": "freedom"}],
		  "routing": {"rules": [{"type": "field", "network": "tcp,udp", "outboundTag": "proxy"}]}}`
		viaRaw := `{"outbounds": [` + socksOutbound("proxy", via.port()) + `],
		  "routing": {"rules": [{"type": "field", "network": "tcp,udp", "outboundTag": "proxy"}]}}`
		if auto {
			viaRaw = `{"outbounds": [` + socksOutbound("proxy", via.port()) + `, ` + socksOutbound("proxy-2", via.port()) + `],
			  "routing": {"balancers": [{"tag": "balancer", "selector": ["proxy"], "strategy": {"type": "random"}}],
			              "rules": [{"type": "field", "network": "tcp,udp", "balancerTag": "balancer"}]}}`
		}
		name := map[bool]string{false: "one server", true: "an auto-select"}[auto]

		// Not chained: both looks go to the home server itself.
		if msg := StartTunnel(raw, -1); msg != "" {
			t.Fatal(msg)
		}
		if ms := ChainProbe(true, site.URL, 3000); ms < 0 {
			t.Errorf("%s: the plain server didn't answer by itself", name)
		}
		if len(via.seen()) != 0 || !reflect.DeepEqual(home.seen(), []string{siteAddress}) {
			t.Errorf("%s, plain: the home server was asked for %v, the bypass for %v", name, home.seen(), via.seen())
		}
		_ = Stop()

		chained := ChainConfig(raw, viaRaw)
		if chained == "" {
			t.Fatalf("%s: nothing chained", name)
		}
		if msg := StartTunnel(chained, -1); msg != "" {
			t.Fatalf("%s: %s", name, msg)
		}
		if ms := ChainProbe(false, site.URL, 3000); ms < 0 {
			t.Errorf("%s: no answer through the bypass", name)
		}
		// The bypass was asked for the home server, and the home server for the site.
		if !reflect.DeepEqual(via.seen(), []string{homeAddress}) || !reflect.DeepEqual(home.seen(), []string{siteAddress, siteAddress}) {
			t.Errorf("%s, chained: the bypass was asked for %v, the home server for %v", name, via.seen(), home.seen())
		}
		if ms := ChainProbe(true, site.URL, 3000); ms < 0 {
			t.Errorf("%s: no answer by itself", name)
		}
		if len(via.seen()) != 1 || len(home.seen()) != 3 {
			t.Errorf("%s, the look by itself: the bypass was asked for %v, the home server for %v", name, via.seen(), home.seen())
		}
		// Traffic of the tunnel (by the rules) goes through the bypass too.
		if ms, err := MeasureRunningDelay(site.URL, 3000); err != nil || ms < 0 {
			t.Errorf("%s: no answer by the rules: %v", name, err)
		}
		if len(via.seen()) != 2 {
			t.Errorf("%s, by the rules: the bypass was asked for %v", name, via.seen())
		}
		_ = Stop()

		// The bypass is down: no answer through it, the server by itself still answers.
		_ = via.listener.Close()
		if msg := StartTunnel(chained, -1); msg != "" {
			t.Fatalf("%s: %s", name, msg)
		}
		if ms := ChainProbe(false, site.URL, 1500); ms >= 0 {
			t.Errorf("%s: an answer through a bypass that is down", name)
		}
		if ms := ChainProbe(true, site.URL, 3000); ms < 0 {
			t.Errorf("%s: no answer by itself with the bypass down", name)
		}
		_ = Stop()
	}
	if ChainProbe(true, site.URL, 500) != -1 {
		t.Error("an answer with no core running")
	}
}

// With FURK_SUBSCRIPTION set to a file with a real subscription (the JSON array of configs): every home
// server chained through every server it would go through makes a config the core takes.
func TestChainsOfARealSubscription(t *testing.T) {
	path := os.Getenv("FURK_SUBSCRIPTION")
	if path == "" {
		t.Skip("FURK_SUBSCRIPTION is not set")
	}
	body, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	parsed, err := parseSubscription(string(body))
	if err != nil {
		t.Fatal(err)
	}
	servers := make([]chainServer, len(parsed.Servers))
	configs := map[string]string{}
	for i, e := range parsed.Servers {
		servers[i] = chainServer{Key: e.Key, Remarks: e.Remarks, Kind: e.Kind, Flag: e.Flag, Title: e.Title, Summary: e.Summary}
		configs[e.Key] = parsed.Configs[i]
	}
	lists := chainListsOf(servers, parseWhitelistConfig(""))
	t.Logf("%d entries: %d candidates with their headers, %d on by default", len(servers), len(lists.Candidates), len(lists.Defaults))
	if len(lists.Defaults) == 0 {
		t.Fatal("no defaults")
	}
	chains := 0
	for key, vias := range lists.Vias {
		for _, via := range vias {
			chained := ChainConfig(configs[key], configs[via])
			if chained == "" {
				if Chainable(configs[key]) {
					t.Errorf("%s through %s: nothing chained", key, via)
				}
				continue
			}
			chains++
			// As the extension starts it: bound to the phone's interface, and in compatibility mode; with a
			// server of its own for an address of «Через VPN».
			for _, options := range []string{
				`{"interface": "en0", "routing": {"enabled": true, "proxy": ["domain:example.com"], "proxyServers": {"domain:example.com": "other"}},
				  "bridge": {"port": 1081, "user": "furk", "pass": "x"}}`,
				`{"noDirect": true, "routing": {"enabled": true, "proxy": ["domain:example.com"], "proxyServers": {"domain:example.com": "other"}}}`,
			} {
				var parsedOptions map[string]any
				_ = json.Unmarshal([]byte(options), &parsedOptions)
				parsedOptions["routeServers"] = map[string]string{"other": configs[via]}
				optionsJSON, _ := json.Marshal(parsedOptions)
				built, err := BuildTunnelConfig(chained, string(optionsJSON))
				if err != nil {
					t.Errorf("%s through %s: %v", key, via, err)
					continue
				}
				cfg := mustParse(t, built)
				// Not the TUN inbound: there is no tunnel here.
				var inbounds []any
				list, _ := cfg["inbounds"].([]any)
				for _, in := range list {
					if stringOf(asMap(in)["protocol"]) != "tun" {
						inbounds = append(inbounds, in)
					}
				}
				cfg["inbounds"] = inbounds
				loaded, err := loadConfig(encodeConfig(cfg))
				if err != nil {
					t.Errorf("%s through %s: %v", key, via, err)
					continue
				}
				inst, err := core.New(loaded)
				if err != nil {
					t.Errorf("%s through %s: %v", key, via, err)
					continue
				}
				_ = inst.Close()
			}
		}
	}
	t.Logf("%d chains built and taken by the core", chains)
}
