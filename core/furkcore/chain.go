package furkcore

import (
	"bytes"
	"encoding/json"
	"fmt"
	"sort"
	"strings"
	"time"
)

// Servers of the subscription brought into the config of another one, a port of the Android app's
// XrayConfigBuilder (importServer, chain):
//
//   - Settings → Routing → «Через VPN»: an address with a server of its own goes through that server,
//     everything else through the connected one (routeServers of BuildTunnelConfig);
//   - Settings → «Проксировать сервера»: a home server the phone's network doesn't let through is reached
//     through a bypass server that works there (ChainConfig) — the phone connects to the bypass and the
//     bypass to the home server, so the sites see the home server's address.
//
// Tags of what is brought in start with these: the templates pick servers by the beginning of the tag
// ("proxy", "reserve") and must not pick them.
const (
	// "xroute<n>-": a server the addresses of «Через VPN» go through.
	routePrefix = "xroute"
	// The bypass the connected server is reached through, and the loopback that leads to its balancer.
	chainPrefix  = "xchain-"
	chainLoopTag = "xloop"
	// The connected server's own outbounds as they were, next to the ones sent through the bypass: the
	// look whether it answers by itself again goes through these (ChainProbe).
	directPrefix = "xdirect-"

	// How many servers of their own the addresses of «Через VPN» can have at once, and how many outbounds
	// those may bring in together: an auto-select comes with all its servers and their checks, and the
	// tunnel's extension is killed at about 50 MB. Addresses of the servers beyond that go through the
	// connected one. (The Android app has 8 servers and no second limit.)
	maxRouteServers   = 4
	maxRouteOutbounds = 32

	// A look asks this many of the server's outbounds at once: any of them answering is an answer.
	maxProbeTags = 8
)

var (
	// What can't be sent through another server: only TCP can.
	udpProtocols = map[string]bool{"hysteria": true, "wireguard": true}
	udpNetworks  = map[string]bool{"hysteria": true, "kcp": true, "mkcp": true, "quic": true}
)

// borrowedTag: the outbound came from another server of the subscription, or is a copy made for the looks.
func borrowedTag(tag string) bool {
	return strings.HasPrefix(tag, routePrefix) || strings.HasPrefix(tag, chainPrefix) ||
		strings.HasPrefix(tag, directPrefix) || strings.HasPrefix(tag, chainLoopTag)
}

func copyMap(m map[string]any) map[string]any {
	out := make(map[string]any, len(m)+1)
	for k, v := range m {
		out[k] = v
	}
	return out
}

func encodeConfig(cfg map[string]any) string {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(cfg); err != nil {
		return ""
	}
	return strings.TrimSpace(buf.String())
}

// dialerOf is the outbound this one opens its connections through (the template's "fragment", a chain), or "".
func dialerOf(ob map[string]any) string {
	if d := stringOf(asMap(asMap(ob["streamSettings"])["sockopt"])["dialerProxy"]); d != "" {
		return d
	}
	return stringOf(asMap(ob["proxySettings"])["tag"])
}

// withDialer is a copy of the outbound that opens its connections through tag (through nothing when "").
func withDialer(ob map[string]any, tag string) map[string]any {
	out := copyMap(ob)
	stream := copyMap(asMap(ob["streamSettings"]))
	had := stream["sockopt"] != nil
	sockopt := copyMap(asMap(stream["sockopt"]))
	if tag != "" {
		sockopt["dialerProxy"] = tag
	} else {
		delete(sockopt, "dialerProxy")
	}
	if tag != "" || had {
		stream["sockopt"] = sockopt
		out["streamSettings"] = stream
	}
	// The older way to say the same; one of the two is enough.
	delete(out, "proxySettings")
	return out
}

// catchAllRule is the rule a template ends with: everything no other rule took, to a server or a balancer.
func catchAllRule(rules []any) map[string]any {
	var last map[string]any
	for _, rule := range rules {
		rm := asMap(rule)
		if rm == nil || (rm["balancerTag"] == nil && rm["outboundTag"] == nil) {
			continue
		}
		conditional := false
		for k := range rm {
			conditional = conditional || ruleConditions[k]
		}
		if !conditional {
			last = rm
		}
	}
	return last
}

func prefixedList(list []any, prefix string) []any {
	out := make([]any, len(list))
	for i, v := range list {
		if s, ok := v.(string); ok {
			out[i] = prefix + s
		} else {
			out[i] = v
		}
	}
	return out
}

// anchored puts prefix after every "^" that starts a pattern or a branch of it (not the one in "[^a]" or
// an escaped one): "^proxyfav" is for "xroute1-proxyfav" now.
func anchored(pattern string, prefix string) string {
	var b strings.Builder
	var previous rune
	for _, r := range pattern {
		b.WriteRune(r)
		if r == '^' && previous != '\\' && previous != '[' {
			b.WriteString(prefix)
		}
		previous = r
	}
	return b.String()
}

// importServer brings another server of the subscription (foreign, a whole config of its own) into the
// config being built: its servers with prefix before their tags (and what they open their connections
// through) and, for an auto-select, its balancer and the checks the balancer picks by. Returns where
// routing sends traffic for it ("outboundTag" or "balancerTag" and the tag); ok is false when foreign has
// no server. Nothing of foreign or of what routing and top held before is changed in place.
func importServer(foreign map[string]any, prefix string, outbounds *[]any, routing map[string]any, top map[string]any) (key, tag string, ok bool) {
	var all []map[string]any
	list, _ := foreign["outbounds"].([]any)
	for _, o := range list {
		if ob := asMap(o); ob != nil {
			all = append(all, ob)
		}
	}
	var proxies []int
	indexOfTag := map[string]int{}
	for i, ob := range all {
		if proxyProtocols[stringOf(ob["protocol"])] {
			proxies = append(proxies, i)
		}
		if t := stringOf(ob["tag"]); t != "" {
			indexOfTag[t] = i
		}
	}
	if len(proxies) == 0 {
		return "", "", false
	}
	// The servers, and what they open their connections through.
	var taken []int
	isTaken := map[int]bool{}
	var take func(int)
	take = func(i int) {
		if isTaken[i] {
			return
		}
		isTaken[i] = true
		taken = append(taken, i)
		if j, found := indexOfTag[dialerOf(all[i])]; found {
			take(j)
		}
	}
	for _, i := range proxies {
		take(i)
	}
	newTag := func(i int) string {
		t := stringOf(all[i]["tag"])
		if t == "" {
			t = fmt.Sprintf("n%d", i)
		}
		return prefix + t
	}
	renamed := func(tag string) string {
		if i, found := indexOfTag[tag]; found && isTaken[i] {
			return newTag(i)
		}
		return ""
	}
	for _, i := range taken {
		var moved map[string]any
		if d := dialerOf(all[i]); d != "" {
			moved = withDialer(all[i], renamed(d))
		} else {
			moved = copyMap(all[i])
		}
		moved["tag"] = newTag(i)
		*outbounds = append(*outbounds, moved)
	}

	foreignRouting := asMap(foreign["routing"])
	foreignRules, _ := foreignRouting["rules"].([]any)
	last := catchAllRule(foreignRules)
	var balancer map[string]any
	if balancerTag := stringOf(last["balancerTag"]); balancerTag != "" {
		balancers, _ := foreignRouting["balancers"].([]any)
		for _, b := range balancers {
			if bm := asMap(b); bm != nil && stringOf(bm["tag"]) == balancerTag {
				balancer = bm
				break
			}
		}
	}
	if balancer == nil {
		if t := renamed(stringOf(last["outboundTag"])); t != "" {
			return "outboundTag", t, true
		}
		return "outboundTag", newTag(proxies[0]), true
	}

	moved := copyMap(balancer)
	tag = prefix + stringOf(balancer["tag"])
	moved["tag"] = tag
	selector, _ := balancer["selector"].([]any)
	moved["selector"] = prefixedList(selector, prefix)
	if fallback := stringOf(balancer["fallbackTag"]); fallback != "" {
		if r := renamed(fallback); r != "" {
			moved["fallbackTag"] = r
		} else {
			delete(moved, "fallbackTag")
		}
	}
	if strategy := asMap(balancer["strategy"]); strategy != nil {
		settings := asMap(strategy["settings"])
		if costs, has := settings["costs"].([]any); has {
			movedCosts := make([]any, len(costs))
			for i, c := range costs {
				movedCosts[i] = c
				cost := asMap(c)
				match, isText := cost["match"].(string)
				// A cost without "regexp" matches anywhere in the tag as it is.
				if !isText || (cost["regexp"] != true && cost["regexp"] != "true") {
					continue
				}
				renamedCost := copyMap(cost)
				renamedCost["match"] = anchored(match, prefix)
				movedCosts[i] = renamedCost
			}
			newSettings := copyMap(settings)
			newSettings["costs"] = movedCosts
			newStrategy := copyMap(strategy)
			newStrategy["settings"] = newSettings
			moved["strategy"] = newStrategy
		}
	}
	existing, _ := routing["balancers"].([]any)
	routing["balancers"] = append(append([]any(nil), existing...), moved)

	// The balancer picks by the checks of its servers: they join this config's checks, or come with their own.
	for _, section := range []string{"burstObservatory", "observatory"} {
		theirs := asMap(foreign[section])
		if theirs == nil {
			continue
		}
		subjects, _ := theirs["subjectSelector"].([]any)
		selectors := prefixedList(subjects, prefix)
		ours := asMap(top[section])
		if ours == nil {
			added := copyMap(theirs)
			added["subjectSelector"] = selectors
			top[section] = added
			continue
		}
		mine, _ := ours["subjectSelector"].([]any)
		merged := append([]any(nil), mine...)
		seen := map[any]bool{}
		for _, s := range mine {
			if text, isText := s.(string); isText {
				seen[text] = true
			}
		}
		for _, s := range selectors {
			if text, isText := s.(string); isText && seen[text] {
				continue
			}
			merged = append(merged, s)
		}
		joined := copyMap(ours)
		joined["subjectSelector"] = merged
		top[section] = joined
	}
	return "balancerTag", tag, true
}

// importDialer brings via in (importServer, with prefix before its tags) for other servers to open their
// connections through, and returns the tag of the outbound to open them through; ok is false when via has
// no server. A connection can be opened through an outbound, not through a balancer: for an auto-select
// that outbound is a loopback named loopTag, which puts the connection back into routing as if it came from
// the inbound "<loopTag>-in", and a rule, put first in rules, sends that to the balancer.
func importDialer(via map[string]any, prefix, loopTag string, outbounds *[]any, routing, top map[string]any, rules *[]any) (string, bool) {
	key, tag, ok := importServer(via, prefix, outbounds, routing, top)
	if !ok {
		return "", false
	}
	if key == "outboundTag" {
		return tag, true
	}
	inTag := loopTag + "-in"
	*outbounds = append(*outbounds, map[string]any{
		"tag": loopTag, "protocol": "loopback", "settings": map[string]any{"inboundTag": inTag},
	})
	*rules = append([]any{map[string]any{"type": "field", "inboundTag": []any{inTag}, key: tag}}, *rules...)
	return loopTag, true
}

// isLoopRule: the rule that sends what a chain's loopback put back into routing to its bypass.
func isLoopRule(rule any) bool {
	tags, _ := asMap(rule)["inboundTag"].([]any)
	if len(tags) == 0 {
		return false
	}
	for _, t := range tags {
		tag, _ := t.(string)
		if !strings.HasSuffix(tag, "-in") || !strings.HasPrefix(tag, chainLoopTag) {
			return false
		}
	}
	return true
}

// loopRulesFirst: what a chain's loopback puts back into routing goes to its bypass before any other rule sees it.
func loopRulesFirst(rules []any) []any {
	out := make([]any, 0, len(rules))
	for _, r := range rules {
		if isLoopRule(r) {
			out = append(out, r)
		}
	}
	if len(out) == 0 {
		return rules
	}
	for _, r := range rules {
		if !isLoopRule(r) {
			out = append(out, r)
		}
	}
	return out
}

// dialedByPhone lists the indexes of the servers the phone connects to itself, over TCP: what can be sent
// through another server. One that already goes through another server of the config follows it.
func dialedByPhone(outbounds []any) []int {
	byTag := map[string]map[string]any{}
	for _, o := range outbounds {
		if ob := asMap(o); ob != nil && stringOf(ob["tag"]) != "" {
			byTag[stringOf(ob["tag"])] = ob
		}
	}
	var result []int
	for i, o := range outbounds {
		ob := asMap(o)
		protocol := stringOf(ob["protocol"])
		network := strings.ToLower(stringOf(asMap(ob["streamSettings"])["network"]))
		switch {
		case ob == nil, !proxyProtocols[protocol], udpProtocols[protocol], udpNetworks[network]:
			continue
		case borrowedTag(stringOf(ob["tag"])), stringOf(ob["tag"]) == pingBridgeDialTag:
			continue
		// A separator: a server at 0.0.0.0 that never connects.
		case addressOf(ob) == "0.0.0.0":
			continue
		case proxyProtocols[stringOf(byTag[dialerOf(ob)]["protocol"])]:
			continue
		}
		result = append(result, i)
	}
	return result
}

// Chainable tells whether ChainConfig has anything to send through another server in raw.
func Chainable(raw string) bool {
	cfg, err := parseConfig(raw)
	if err != nil {
		return false
	}
	outbounds, _ := cfg["outbounds"].([]any)
	return len(dialedByPhone(outbounds)) > 0
}

// ChainConfig returns raw (a server config from the subscription) with its servers reached through via,
// another server of the subscription: an LTE auto-select, a bypass server. Everything else of raw (routing,
// DNS, its own auto-select) stays. The servers as they were stay too, under "xdirect-" names nothing routes
// to: ChainProbe asks through them whether the server answers by itself again. "" when nothing of raw can
// be sent through another server or via has no server.
func ChainConfig(raw string, via string) string {
	source, err := parseConfig(raw)
	if err != nil {
		return ""
	}
	foreign, err := parseConfig(via)
	if err != nil {
		return ""
	}
	list, _ := source["outbounds"].([]any)
	outbounds := append([]any(nil), list...)
	direct := dialedByPhone(outbounds)
	if len(direct) == 0 {
		return ""
	}
	routing := copyMap(asMap(source["routing"]))
	templateRules, _ := routing["rules"].([]any)
	rules := append([]any(nil), templateRules...)
	dialer, ok := importDialer(foreign, chainPrefix, chainLoopTag, &outbounds, routing, source, &rules)
	if !ok {
		return ""
	}
	for _, i := range direct {
		ob := asMap(outbounds[i])
		if tag := stringOf(ob["tag"]); tag != "" {
			own := copyMap(ob)
			own["tag"] = directPrefix + tag
			outbounds = append(outbounds, own)
		}
		outbounds[i] = withDialer(ob, dialer)
	}
	routing["rules"] = rules
	source["outbounds"] = outbounds
	source["routing"] = routing
	return encodeConfig(source)
}

// chainProbeTags lists the outbounds a look goes through: the connected server's own ones, as the core runs
// them (through the bypass when it is chained) or, for direct, the way they connect by themselves.
func chainProbeTags(cfg map[string]any, direct bool) []string {
	outbounds, _ := cfg["outbounds"].([]any)
	var copies []string
	for _, o := range outbounds {
		if tag := stringOf(asMap(o)["tag"]); strings.HasPrefix(tag, directPrefix) {
			copies = append(copies, tag)
		}
	}
	var own []string
	for _, i := range dialedByPhone(outbounds) {
		if tag := stringOf(asMap(outbounds[i])["tag"]); tag != "" {
			own = append(own, tag)
		}
	}
	// Chained, the server's own outbounds go through the bypass's (dialedByPhone passes them over).
	chained := len(copies) > 0
	if chained {
		own = own[:0]
		for _, tag := range copies {
			own = append(own, strings.TrimPrefix(tag, directPrefix))
		}
	}
	tags := own
	if direct && chained {
		tags = copies
	}
	if len(tags) > maxProbeTags {
		tags = tags[:maxProbeTags]
	}
	return tags
}

// ChainProbe fetches testURL through the connected server of the running core and returns the delay in
// milliseconds, -1 when it didn't answer. direct: the way the server connects by itself, whatever the core
// sends its traffic through now; otherwise the way the core runs it (through its bypass when chained).
// The tunnel's extension has no room for a test core of its own next to the running one (it is killed at
// about 50 MB), so the looks the Android app makes on throwaway cores go through the running one here.
func ChainProbe(direct bool, testURL string, timeoutMs int32) int64 {
	mu.Lock()
	inst := instance
	mu.Unlock()
	if inst == nil {
		return -1
	}
	runningConfig.mu.Lock()
	raw := runningConfig.json
	runningConfig.mu.Unlock()
	cfg, err := parseConfig(raw)
	if err != nil {
		return -1
	}
	tags := chainProbeTags(cfg, direct)
	if len(tags) == 0 {
		return -1
	}
	timeout := time.Duration(timeoutMs) * time.Millisecond
	results := make(chan int64, len(tags))
	for _, tag := range tags {
		go func(tag string) {
			ms, err := httpDelay(inst, tag, testURL, timeout)
			if err != nil {
				ms = -1
			}
			results <- ms
		}(tag)
	}
	for range tags {
		if ms := <-results; ms >= 0 {
			return ms
		}
	}
	return -1
}

// routeTarget is where routing sends the addresses of one server of «Через VPN».
type routeTarget struct{ key, tag string }

// importRouteServers brings in the servers the addresses of «Через VPN» go through (servers: their raw
// configs by key), each once and only when something goes there, and returns where routing sends traffic for
// each. A server the subscription no longer has, and the ones beyond maxRouteServers or maxRouteOutbounds,
// are left out: their addresses go through the connected server.
func importRouteServers(r *routingOptions, servers map[string]string, outbounds *[]any, routing map[string]any, top map[string]any) map[string]routeTarget {
	targets := map[string]routeTarget{}
	if len(r.ProxyServers) == 0 || len(servers) == 0 {
		return targets
	}
	wantedSet := map[string]bool{}
	for _, entry := range r.Proxy {
		if key := r.ProxyServers[entry]; key != "" && servers[key] != "" {
			wantedSet[key] = true
		}
	}
	wanted := make([]string, 0, len(wantedSet))
	for key := range wantedSet {
		wanted = append(wanted, key)
	}
	sort.Strings(wanted)
	brought := 0
	for index, key := range wanted {
		if len(targets) >= maxRouteServers {
			break
		}
		foreign, err := parseConfig(servers[key])
		if err != nil {
			continue
		}
		size := len(proxyOutbounds(foreign))
		if size == 0 || brought+size > maxRouteOutbounds {
			continue
		}
		routeKey, tag, ok := importServer(foreign, fmt.Sprintf("%s%d-", routePrefix, index+1), outbounds, routing, top)
		if !ok {
			continue
		}
		brought += size
		targets[key] = routeTarget{routeKey, tag}
	}
	return targets
}
