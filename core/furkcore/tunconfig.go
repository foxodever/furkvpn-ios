package furkcore

import (
	"bytes"
	"encoding/json"
	"fmt"
	"sort"
	"strconv"
	"strings"
)

// BuildTunnelConfig turns a server config from the subscription into the config the iOS tunnel
// runs, like the Android app's XrayConfigBuilder: the panel's local socks/http inbounds are
// replaced by Xray's own TUN inbound, DNS from the TUN is answered by Xray's DNS module, and
// traffic counters are enabled. Everything else — outbounds, routing rules, balancers,
// observatory — is used exactly as the panel sent it.

const (
	tunTag        = "tun-in"
	dnsOutTag     = "dns-out"
	userDirectTag = "user-direct"
	userBlockTag  = "user-block"
	tunMTU        = 1500

	// Where QUIC that must not get through is left without an answer (userRules): a DNS outbound that
	// takes no question, so it drops every packet and opens nothing. Unlike a server that refuses, it
	// keeps the connection: Xray's TUN tells UDP connections apart by the sender's port alone, so whatever
	// that port sends next (the browser repeating itself) is dropped here too, for as long as packets keep
	// coming and quicSinkIdle seconds after the last one (the policy level of its own).
	quicSinkTag   = "user-quic-sink"
	quicSinkLevel = 443
	quicSinkIdle  = 30
	visionFlow    = "xtls-rprx-vision"
)

// tunnelOptions come from the app: optionsJSON of BuildTunnelConfig.
type tunnelOptions struct {
	LogLevel string          `json:"logLevel"`
	Routing  *routingOptions `json:"routing"`
	// Tag of the auto-select server that was best a moment ago, to start the balancer with.
	Fallback string `json:"fallback"`
	// The phone's own network interface ("en0", "pdp_ip0"): every connection of the core is bound
	// to it, so none of them can loop back into the tunnel the core itself serves.
	Interface string `json:"interface"`
	// Where iOS doesn't let the extension past its own tunnel (see compat.go), nothing goes direct:
	// rules that would send traffic out of the phone directly send it through the server.
	NoDirect bool `json:"noDirect"`
	// The tunnel takes every connection of the phone (includeAllNetworks): the app's pings come in through
	// this bridge (pingbridge.go).
	Bridge *pingBridge `json:"bridge"`
	// The servers of the subscription the addresses of Settings → Routing → «Через VPN» go through
	// (routing.proxyServers), their raw configs by key (chain.go).
	RouteServers map[string]string `json:"routeServers"`
}

// routingOptions are Settings → Routing; missing switches take the app's defaults.
type routingOptions struct {
	Enabled   *bool    `json:"enabled"`
	LanDirect *bool    `json:"lanDirect"`
	RuDirect  *bool    `json:"ruDirect"`
	Direct    []string `json:"direct"`
	Proxy     []string `json:"proxy"`
	Block     []string `json:"block"`
	// An address of «Через VPN» → the key of the server it goes through; the others go through the
	// connected one.
	ProxyServers map[string]string `json:"proxyServers"`
}

func (r *routingOptions) on(v *bool, def bool) bool {
	if v == nil {
		return def
	}
	return *v
}

var ruleConditions = map[string]bool{
	"domain": true, "ip": true, "port": true, "sourcePort": true, "source": true,
	"protocol": true, "inboundTag": true, "user": true, "attrs": true,
}

// BuildTunnelConfig returns the config to run for raw (a server config from the subscription).
// optionsJSON: {"logLevel": "error", "routing": {"enabled": true, "lanDirect": true, "ruDirect":
// false, "direct": [...], "proxy": [...], "block": [...]}, "fallback": "proxy-2"}.
func BuildTunnelConfig(raw string, optionsJSON string) (string, error) {
	cfg, err := parseConfig(raw)
	if err != nil {
		return "", fmt.Errorf("parse config: %w", err)
	}
	var opts tunnelOptions
	if strings.TrimSpace(optionsJSON) != "" {
		if err := json.Unmarshal([]byte(optionsJSON), &opts); err != nil {
			return "", fmt.Errorf("parse options: %w", err)
		}
	}
	if opts.LogLevel == "" {
		opts.LogLevel = "error"
	}
	if opts.Routing == nil {
		opts.Routing = &routingOptions{}
	}
	out := buildTunnelConfig(cfg, opts)
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(out); err != nil {
		return "", err
	}
	return strings.TrimSpace(buf.String()), nil
}

func buildTunnelConfig(source map[string]any, opts tunnelOptions) map[string]any {
	out := map[string]any{}
	for k, v := range source {
		out[k] = v
	}
	delete(out, "remarks")
	delete(out, "remnawave")

	var sniffing any = map[string]any{
		"enabled": true, "destOverride": []any{"http", "tls", "quic"}, "routeOnly": false,
	}
	inbounds, _ := source["inbounds"].([]any)
	for _, in := range inbounds {
		if s, ok := asMap(in)["sniffing"].(map[string]any); ok {
			sniffing = s
			break
		}
	}
	tunSettings := map[string]any{"name": "tun0", "mtu": tunMTU}
	if opts.Interface != "" {
		// Binds what the core dials outside the outbounds' own settings too (Xray's dialer controller).
		tunSettings["autoOutboundsInterface"] = opts.Interface
	}
	tunInbounds := []any{map[string]any{
		"tag": tunTag, "protocol": "tun", "port": 0,
		"settings": tunSettings,
		"sniffing": sniffing,
	}}
	if opts.Bridge.usable() {
		tunInbounds = append(tunInbounds, pingBridgeInbound(opts.Bridge))
	}
	out["inbounds"] = tunInbounds

	// DNS queries arriving from the TUN are resolved by Xray's DNS module (the panel's "dns" servers).
	sourceOutbounds, _ := source["outbounds"].([]any)
	outbounds := append([]any(nil), sourceOutbounds...)
	var templateOutbounds []map[string]any
	for _, o := range sourceOutbounds {
		if ob, ok := o.(map[string]any); ok {
			templateOutbounds = append(templateOutbounds, ob)
		}
	}
	dnsTag := ""
	for _, ob := range templateOutbounds {
		if stringOf(ob["protocol"]) == "dns" {
			dnsTag = stringOf(ob["tag"])
			break
		}
	}
	if dnsTag == "" {
		dnsTag = dnsOutTag
		outbounds = append(outbounds, map[string]any{"tag": dnsOutTag, "protocol": "dns"})
	}

	routing := map[string]any{}
	for k, v := range asMap(source["routing"]) {
		routing[k] = v
	}
	templateRules, _ := routing["rules"].([]any)
	var rules []any
	rules = append(rules, map[string]any{
		"type": "field", "inboundTag": []any{tunTag}, "port": "53", "outboundTag": dnsTag,
	})
	// The user's own rules go before the panel's ones.
	if r := opts.Routing; r.on(r.Enabled, true) {
		// Addresses of «Через VPN» with a server of their own: the servers are brought in first.
		own := importRouteServers(r, opts.RouteServers, &outbounds, routing, out)
		rules = append(rules, userRules(r, templateOutbounds, templateRules, &outbounds, own, routing)...)
	}
	rules = append(rules, templateRules...)
	if opts.NoDirect {
		rules = withoutDirect(rules, outbounds, templateOutbounds, templateRules)
	}
	// A chain's own rule (ChainConfig) comes with the template's: before the user's rules and the DNS one.
	rules = loopRulesFirst(rules)
	if opts.Bridge.usable() {
		// After withoutDirect: the pings go straight out even in compatibility mode.
		rules = append([]any{pingBridgeRule()}, rules...)
		outbounds = append(outbounds, pingBridgeOutbound())
	}
	routing["rules"] = rules
	// Auto-select sends traffic to the balancer's fallback until its first checks finish and while
	// none of its servers answers; start with the server that was best a moment ago.
	if fb := opts.Fallback; fb != "" && hasOutboundTag(outbounds, fb) {
		if balancers, ok := routing["balancers"].([]any); ok {
			patched := make([]any, len(balancers))
			for i, b := range balancers {
				patched[i] = b
				balancer, ok := b.(map[string]any)
				if !ok {
					continue
				}
				selectors, _ := balancer["selector"].([]any)
				for _, s := range selectors {
					if sel, ok := s.(string); ok && strings.HasPrefix(fb, sel) {
						copied := map[string]any{}
						for k, v := range balancer {
							copied[k] = v
						}
						copied["fallbackTag"] = fb
						patched[i] = copied
						break
					}
				}
			}
			routing["balancers"] = patched
		}
	}
	out["routing"] = routing
	if opts.Interface != "" {
		bindOutbounds(outbounds, opts.Interface)
	}
	out["outbounds"] = outbounds

	// Servers are reached over IPv4; AAAA answers would make apps try IPv6 destinations that the
	// TUN accepts but the proxy cannot reach.
	dns := map[string]any{}
	if d, ok := source["dns"].(map[string]any); ok {
		for k, v := range d {
			dns[k] = v
		}
	}
	// No servers (no dns section, or one with hosts only): Xray would ask the system's resolver, which for
	// the tunnel's extension is the tunnel's own DNS.
	if servers, _ := dns["servers"].([]any); len(servers) == 0 {
		dns["servers"] = []any{"1.1.1.1", "8.8.8.8"}
	}
	dns["queryStrategy"] = "UseIPv4"
	// A plain (UDP) nameserver keeps one connection through whichever server auto-select picked
	// when it opened, and every DNS query of the phone (and of routing) goes through it for as long
	// as answers keep coming: a slow server keeps all DNS slow even after auto-select has moved on.
	// Over TCP every query is a new connection that the balancer sends to a live server.
	servers, _ := dns["servers"].([]any)
	tcpServers := make([]any, len(servers))
	for i, s := range servers {
		tcpServers[i] = dnsOverTCP(s)
	}
	dns["servers"] = tcpServers
	// An expired answer is given right away while a fresh one is fetched in the background, so a
	// server switch doesn't stall every site for the length of a DNS query.
	if _, ok := dns["serveStale"]; !ok {
		dns["serveStale"] = true
	}
	out["dns"] = dns

	out["stats"] = map[string]any{}
	policy := map[string]any{}
	for k, v := range asMap(source["policy"]) {
		policy[k] = v
	}
	system := map[string]any{}
	for k, v := range asMap(policy["system"]) {
		system[k] = v
	}
	system["statsInboundUplink"] = true
	system["statsInboundDownlink"] = true
	policy["system"] = system
	if hasOutboundTag(outbounds, quicSinkTag) {
		levels := map[string]any{}
		for k, v := range asMap(policy["levels"]) {
			levels[k] = v
		}
		levels[strconv.Itoa(quicSinkLevel)] = map[string]any{"connIdle": quicSinkIdle}
		policy["levels"] = levels
	}
	out["policy"] = policy

	// Never write visited addresses to the system log.
	out["log"] = map[string]any{"loglevel": opts.LogLevel, "access": "none", "dnsLog": false}
	return out
}

func hasOutboundTag(outbounds []any, tag string) bool {
	for _, o := range outbounds {
		if stringOf(asMap(o)["tag"]) == tag {
			return true
		}
	}
	return false
}

// userRules are the rules from Settings → Routing: blocked first, then direct (with the LAN and .ru
// presets), then through VPN. "Through VPN" uses the same route as the panel's catch-all rule, so it
// also works for auto-select configs with balancers; an address with a server of its own goes where own
// says for that server (importRouteServers); routing: the section their balancers are in.
//
// QUIC (HTTP/3) of a site gets a rule of its own where the site's rule would end it at once: a site whose
// own server takes no QUIC (refusesQuic). Xray knows the site of a QUIC connection from its first packets
// only. When that connection is ended, the browser's next packet from the same port starts a new one, and
// what a browser repeats is often a part of the greeting with no name to read: no site, no rule of the
// user's, and the connected server carries it. So a site with a server of its own was reached through the
// connected one, every other time. In quicSinkTag the connection stays and takes the repeats with it; the
// browser gets no answer and goes on over TCP, where the name is always there. The same as in the Android
// app's XrayConfigBuilder, but for «Блокировать»: this core's "blackhole" keeps a UDP connection by itself
// and drops what comes for half a minute and more, so a blocked site's repeats have no way past it
// (TestQuicThroughTheTunnel sends them through a TUN device and counts what the connected server gets).
func userRules(r *routingOptions, templateOutbounds []map[string]any, templateRules []any, outbounds *[]any, own map[string]routeTarget, routing map[string]any) []any {
	tagOf := func(protocol, fallbackTag string) string {
		for _, ob := range templateOutbounds {
			if stringOf(ob["protocol"]) == protocol {
				if tag := stringOf(ob["tag"]); tag != "" {
					return tag
				}
				break
			}
		}
		if !hasOutboundTag(*outbounds, fallbackTag) {
			*outbounds = append(*outbounds, map[string]any{"tag": fallbackTag, "protocol": protocol})
		}
		return fallbackTag
	}

	// No server at all: as the panel has it, there is nothing better.
	proxyKey, proxyTag, _ := serverTarget(templateOutbounds, templateRules)

	sinkTag := func() string {
		if !hasOutboundTag(*outbounds, quicSinkTag) {
			*outbounds = append(*outbounds, map[string]any{
				"tag": quicSinkTag, "protocol": "dns",
				"settings": map[string]any{"userLevel": quicSinkLevel, "rules": []any{map[string]any{"action": "drop"}}},
			})
		}
		return quicSinkTag
	}

	var result []any
	// holdQuic: the sites' QUIC (to port 443) is left without an answer, not sent with the rest.
	add := func(entries []string, target func() (string, string), holdQuic bool) {
		var ips, domains []any
		seen := map[string]bool{}
		for _, e := range entries {
			x := routeToRule(e)
			if x == "" || seen[x] {
				continue
			}
			seen[x] = true
			if isIPOrCIDR(x) {
				ips = append(ips, x)
			} else {
				domains = append(domains, x)
			}
		}
		if len(ips) == 0 && len(domains) == 0 {
			return
		}
		// An outbound for a list is looked for (and made, when the template has none) only when the list has something.
		k, t := target()
		if len(domains) > 0 {
			// Only QUIC gives a site's name over UDP, so with "domain" this is QUIC and nothing else.
			if holdQuic {
				result = append(result, map[string]any{
					"type": "field", "domain": domains, "network": "udp", "port": "443", "outboundTag": sinkTag(),
				})
			}
			result = append(result, map[string]any{"type": "field", "domain": domains, k: t})
		}
		if len(ips) > 0 {
			result = append(result, map[string]any{"type": "field", "ip": ips, k: t})
		}
	}
	add(r.Block, func() (string, string) { return "outboundTag", tagOf("blackhole", userBlockTag) }, false)
	direct := append([]string(nil), r.Direct...)
	if r.on(r.LanDirect, true) {
		direct = append(direct, lanRanges...)
	}
	if r.on(r.RuDirect, false) {
		direct = append(direct, ruDomains...)
	}
	add(direct, func() (string, string) { return "outboundTag", tagOf("freedom", userDirectTag) }, false)
	// Through VPN: the addresses with a server of their own first, server by server, then the rest through
	// the connected one.
	byServer := map[string][]string{}
	var rest []string
	for _, e := range r.Proxy {
		if key := r.ProxyServers[e]; key != "" {
			if _, has := own[key]; has {
				byServer[key] = append(byServer[key], e)
				continue
			}
		}
		rest = append(rest, e)
	}
	keys := make([]string, 0, len(byServer))
	for key := range byServer {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	for _, key := range keys {
		to := own[key]
		add(byServer[key], func() (string, string) { return to.key, to.tag }, refusesQuic(to, *outbounds, routing))
	}
	// With the connected server their repeats have nowhere else to go.
	add(rest, func() (string, string) { return proxyKey, proxyTag }, false)
	return result
}

// refusesQuic: whether QUIC sent to target can be ended as soon as it gets there — by the server itself or
// by any server its balancer may pick (its selectors and its fallback).
func refusesQuic(target routeTarget, outbounds []any, routing map[string]any) bool {
	picked := func(tag string) bool { return tag == target.tag }
	if target.key == "balancerTag" {
		var selectors []string
		fallback := ""
		balancers, _ := routing["balancers"].([]any)
		for _, b := range balancers {
			bm := asMap(b)
			if bm == nil || stringOf(bm["tag"]) != target.tag {
				continue
			}
			list, _ := bm["selector"].([]any)
			for _, item := range list {
				if selector, ok := item.(string); ok {
					selectors = append(selectors, selector)
				}
			}
			fallback = stringOf(bm["fallbackTag"])
			break
		}
		picked = func(tag string) bool {
			if tag == "" {
				return false
			}
			if tag == fallback {
				return true
			}
			for _, selector := range selectors {
				if strings.HasPrefix(tag, selector) {
					return true
				}
			}
			return false
		}
	}
	for _, o := range outbounds {
		if ob := asMap(o); ob != nil && picked(stringOf(ob["tag"])) && outboundRefusesQuic(ob) {
			return true
		}
	}
	return false
}

// outboundRefusesQuic: Xray ends UDP to port 443 at once in a VLESS outbound with the Vision flow
// ("xtls-rprx-vision"; "…-udp443" lets it through), in one with Mux unless told otherwise, and any UDP in
// an HTTP proxy.
func outboundRefusesQuic(ob map[string]any) bool {
	if mux := asMap(ob["mux"]); mux != nil {
		enabled, _ := mux["enabled"].(bool)
		if text, ok := mux["enabled"].(string); ok {
			enabled = text == "true"
		}
		if udp443 := stringOf(mux["xudpProxyUDP443"]); enabled && (udp443 == "" || udp443 == "reject") {
			return true
		}
	}
	settings := asMap(ob["settings"])
	switch stringOf(ob["protocol"]) {
	case "http":
		return true
	case "vless":
		// The flow is the user's, in "vnext" or in the settings themselves (the newer, flat way to write a server).
		if stringOf(settings["flow"]) == visionFlow {
			return true
		}
		servers, _ := settings["vnext"].([]any)
		for _, server := range servers {
			users, _ := asMap(server)["users"].([]any)
			for _, user := range users {
				if stringOf(asMap(user)["flow"]) == visionFlow {
					return true
				}
			}
		}
	}
	return false
}

// proxyTarget is where the panel's catch-all rule sends traffic ("balancerTag" or "outboundTag" and
// the tag), or the first proxy outbound when there is no such rule.
func proxyTarget(templateOutbounds []map[string]any, templateRules []any) (key, tag string) {
	var catchAll map[string]any
	for _, rule := range templateRules {
		rm, ok := rule.(map[string]any)
		if !ok || (rm["balancerTag"] == nil && rm["outboundTag"] == nil) {
			continue
		}
		conditional := false
		for k := range rm {
			conditional = conditional || ruleConditions[k]
		}
		if !conditional {
			catchAll = rm
		}
	}
	switch {
	case catchAll != nil && catchAll["balancerTag"] != nil:
		return "balancerTag", stringOf(catchAll["balancerTag"])
	case catchAll != nil:
		return "outboundTag", stringOf(catchAll["outboundTag"])
	}
	for _, ob := range templateOutbounds {
		if proxyProtocols[stringOf(ob["protocol"])] {
			return "outboundTag", stringOf(ob["tag"])
		}
	}
	if len(templateOutbounds) > 0 && stringOf(templateOutbounds[0]["tag"]) != "" {
		return "outboundTag", stringOf(templateOutbounds[0]["tag"])
	}
	return "outboundTag", "proxy"
}

// serverTarget is where traffic for the server goes: the panel's catch-all (proxyTarget) or, when that sends
// it out directly, the first proxy outbound — "through VPN" must never mean direct. ok is false when the
// config has no proxy outbound to fall back to.
func serverTarget(templateOutbounds []map[string]any, templateRules []any) (key, tag string, ok bool) {
	key, tag = proxyTarget(templateOutbounds, templateRules)
	direct := false
	for _, ob := range templateOutbounds {
		if stringOf(ob["tag"]) == tag && stringOf(ob["protocol"]) == "freedom" {
			direct = true
			break
		}
	}
	if key != "outboundTag" || !direct {
		return key, tag, true
	}
	for _, ob := range templateOutbounds {
		if proxyProtocols[stringOf(ob["protocol"])] && stringOf(ob["tag"]) != "" {
			return "outboundTag", stringOf(ob["tag"]), true
		}
	}
	return key, tag, false
}

// dnsOverTCP: "9.9.9.9" (DNS over UDP) becomes "tcp://9.9.9.9:53"; DoH, local and other servers
// stay as they are.
func dnsOverTCP(server any) any {
	switch s := server.(type) {
	case string:
		if tcp := tcpAddress(s, 53); tcp != "" {
			return tcp
		}
	case map[string]any:
		port := 53
		if p, err := strconv.Atoi(stringOf(s["port"])); err == nil {
			port = p
		}
		tcp := tcpAddress(stringOf(s["address"]), port)
		if tcp == "" {
			return s
		}
		copied := map[string]any{}
		for k, v := range s {
			if k != "port" {
				copied[k] = v
			}
		}
		copied["address"] = tcp
		return copied
	}
	return server
}

func tcpAddress(address string, port int) string {
	switch {
	case strings.Contains(address, "/") || !isIPOrCIDR(address):
		return ""
	case strings.Contains(address, ":"):
		return fmt.Sprintf("tcp://[%s]:%d", address, port)
	}
	return fmt.Sprintf("tcp://%s:%d", address, port)
}
