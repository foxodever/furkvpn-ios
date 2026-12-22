package libxray

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/xtls/xray-core/common/session"
	"github.com/xtls/xray-core/core"
	"github.com/xtls/xray-core/features/extension"
	"github.com/xtls/xray-core/features/outbound"
	"github.com/xtls/xray-core/features/routing"

	xnet "github.com/xtls/xray-core/common/net"
)

// A delay is the time to connect to the server and fetch the test URL through it. Looking up the
// server's address is not part of it: the domain names of the servers are resolved first and the
// test instance connects to the addresses directly.

// MeasureDelay returns the delay in milliseconds of configJSON through a throwaway instance. A
// config with one server is measured through that server; an auto-select config (balancers)
// through its own routing, the way the VPN would send the traffic. The test URL is the config's
// own (its observatory's) when it has one, otherwise testURL.
func MeasureDelay(configJSON string, testURL string, timeoutMs int32) (int64, error) {
	cfg, err := parseConfig(configJSON)
	if err != nil {
		return -1, fmt.Errorf("parse config: %w", err)
	}
	upgradeHysteria(cfg)
	timeout := time.Duration(timeoutMs) * time.Millisecond
	testURL = probeURL(cfg, testURL)
	indexes := proxyOutbounds(cfg)
	if len(indexes) == 0 {
		return -1, errors.New("config has no proxy outbound")
	}
	if hasBalancers(cfg) {
		// A server that cannot be resolved just fails its checks, as it would in the VPN.
		pinServers(cfg, indexes)
		return measureAuto(cfg, testURL, timeout)
	}
	indexes = indexes[:1]
	if err := pinServers(cfg, indexes); err != nil {
		return -1, err
	}
	results, err := measureTags(delayTestConfig(cfg, false), tagOutbounds(cfg, indexes), testURL, timeout)
	if err != nil {
		return -1, err
	}
	return results[0].delay, results[0].err
}

// measureAuto fetches testURL through the routing of an auto-select config: a server with several
// routes to it, or a list of servers the template picks from.
//
// Before its first checks a balancer sends everything to its fallback, and those checks take as long
// as an answer does. So the first request goes to the fallback, and when that one is blocked it
// used to be waited for until the timeout before a second one went where the checks pointed: five
// seconds for a ping of 80 ms. Now a request follows the balancers' choice as soon as it moves, next
// to the ones still on their way, and the first answer is the delay.
func measureAuto(cfg map[string]any, testURL string, timeout time.Duration) (int64, error) {
	inst, err := startTestInstance(delayTestConfig(cfg, true))
	if err != nil {
		return -1, err
	}
	defer inst.Close()
	race := routeRace{
		try: func(ctx context.Context) (int64, error) {
			return httpDelayIn(ctx, inst, "", testURL, timeout)
		},
		picks:   balancerPicks(inst, cfg),
		timeout: timeout,
	}
	if checker, ok := inst.GetFeature(extension.ObservatoryType()).(interface{ Check([]string) }); ok {
		if tags := checkedServers(inst, cfg); len(tags) > 0 {
			race.recheck = func() <-chan struct{} {
				done := make(chan struct{})
				go func() {
					// Ends with the instance: the checks stop when it closes.
					checker.Check(tags)
					close(done)
				}()
				return done
			}
		}
	}
	return race.run()
}

const (
	// How often the balancers are asked where they point.
	pickPoll = 20 * time.Millisecond
	// How long their choice has to stand before a request follows it, while another is on its way:
	// the checks of the routes come in one after another and the choice moves with each, and the
	// answer of a working fallback comes with the check that confirms it.
	pickSettle = 60 * time.Millisecond
	// Requests of one measurement at most: by the fallback, by where the choice moves, and one
	// repeat of a failed one each.
	maxRouteTries = 4
)

// routeRace is one measurement through routing whose choice moves while it goes on.
type routeRace struct {
	// One request through the routing as it is now; ctx ends it.
	try func(ctx context.Context) (int64, error)
	// Where the balancers send traffic now, as text to compare.
	picks func() string
	// Checks every server of auto-select now and closes the channel when all have answered or
	// failed; nil when the checks cannot be asked for.
	recheck func() <-chan struct{}
	// For a request, and for starting new ones.
	timeout time.Duration
}

func (r routeRace) run() (int64, error) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel() // ends the requests still on their way
	type result struct {
		ms  int64
		err error
		// The choice the request went by.
		by string
	}
	results := make(chan result, maxRouteTries)
	started := time.Now()
	// The choice the last request went by, and the choice as last seen with the time it appeared.
	tried := r.picks()
	seen, since := tried, started
	tries, flying := 0, 0
	launch := func() {
		tries++
		flying++
		by := tried
		go func() {
			ms, err := r.try(ctx)
			results <- result{ms, err, by}
		}()
	}
	launch()

	var lastErr error
	// A request by the choice as it stands has failed; it was sent again.
	failed, repeated := false, false
	var checks <-chan struct{}
	rechecked := false
	tick := time.NewTicker(pickPoll)
	defer tick.Stop()
	for {
		select {
		case res := <-results:
			flying--
			if res.err == nil {
				return res.ms, nil
			}
			lastErr = res.err
			if res.by == tried {
				failed = true
			}
		case <-checks:
			checks = nil
		case <-tick.C:
		}
		if now := r.picks(); now != seen {
			seen, since = now, time.Now()
		}
		open := tries < maxRouteTries && time.Since(started) < r.timeout
		switch {
		case open && seen != tried && (flying == 0 || time.Since(since) >= pickSettle):
			tried, failed, repeated = seen, false, false
			launch()
		case open && seen == tried && failed && !repeated:
			// Once more the same way, as it always was: a server may drop a connection now and then.
			failed, repeated = false, true
			launch()
		case flying > 0:
		// Every request has failed and the choice is where the last ones went.
		case !open:
			return -1, lastErr
		case checks != nil:
			// The round of checks asked for below is still going.
		case r.recheck != nil && !rechecked:
			// A fallback that refuses at once fails before the first checks say anything, and a
			// server the checks chose may have stopped answering since: a round asked for here
			// moves the choice if there is somewhere to move, and tells when it is over.
			rechecked = true
			checks = r.recheck()
		default:
			return -1, lastErr
		}
	}
}

// balancerPicks tells where the config's balancers send traffic now: their choice, or the fallback
// while they have none.
func balancerPicks(inst *core.Instance, cfg map[string]any) func() string {
	router, _ := inst.GetFeature(routing.RouterType()).(routing.BalancerPrincipleTarget)
	type balancer struct{ tag, fallback string }
	var balancers []balancer
	routingSection, _ := cfg["routing"].(map[string]any)
	list, _ := routingSection["balancers"].([]any)
	for _, b := range list {
		entry, _ := b.(map[string]any)
		tag, _ := entry["tag"].(string)
		fallback, _ := entry["fallbackTag"].(string)
		if tag != "" {
			balancers = append(balancers, balancer{tag, fallback})
		}
	}
	return func() string {
		var out strings.Builder
		for _, b := range balancers {
			var targets []string
			if router != nil {
				found, _ := router.GetPrincipleTarget(b.tag)
				for _, t := range found {
					if t != "" {
						targets = append(targets, t)
					}
				}
			}
			if len(targets) == 0 {
				targets = []string{b.fallback}
			}
			out.WriteString(strings.Join(targets, ","))
			out.WriteByte(';')
		}
		return out.String()
	}
}

// checkedServers lists the servers the observatory of inst is set to check, those without a result
// yet too.
func checkedServers(inst *core.Instance, cfg map[string]any) []string {
	burst, _ := cfg["burstObservatory"].(map[string]any)
	list, _ := burst["subjectSelector"].([]any)
	var selectors []string
	for _, item := range list {
		if s, ok := item.(string); ok {
			selectors = append(selectors, s)
		}
	}
	if len(selectors) == 0 {
		return nil
	}
	hs, ok := inst.GetFeature(outbound.ManagerType()).(outbound.HandlerSelector)
	if !ok {
		return nil
	}
	return hs.Select(selectors)
}

type outboundDelay struct {
	Tag   string `json:"tag"`
	Delay int64  `json:"delay"`
}

// MeasureOutbounds measures every server of a config separately (the servers of an auto-select
// config) and returns JSON: [{"tag":"proxy","delay":120},{"tag":"proxy-2","delay":-1}, ...].
func MeasureOutbounds(configJSON string, testURL string, timeoutMs int32) (string, error) {
	cfg, err := parseConfig(configJSON)
	if err != nil {
		return "", fmt.Errorf("parse config: %w", err)
	}
	upgradeHysteria(cfg)
	testURL = probeURL(cfg, testURL)
	indexes := proxyOutbounds(cfg)
	tags := tagOutbounds(cfg, indexes)
	results := make([]outboundDelay, len(tags))
	for n, tag := range tags {
		results[n] = outboundDelay{Tag: tag, Delay: -1}
	}
	if len(tags) > 0 {
		pinServers(cfg, indexes)
		measured, err := measureTags(delayTestConfig(cfg, false), tags, testURL, time.Duration(timeoutMs)*time.Millisecond)
		if err != nil {
			return "", err
		}
		for n, m := range measured {
			if m.err == nil {
				results[n].Delay = m.delay
			}
		}
	}
	b, err := json.Marshal(results)
	return string(b), err
}

// MeasureRunningDelay measures delay through the currently running instance (respecting its routing).
func MeasureRunningDelay(testURL string, timeoutMs int32) (int64, error) {
	mu.Lock()
	inst := instance
	mu.Unlock()
	if inst == nil {
		return -1, errors.New("xray is not running")
	}
	return httpDelay(inst, "", testURL, time.Duration(timeoutMs)*time.Millisecond)
}

var proxyProtocols = map[string]bool{
	"vless": true, "vmess": true, "trojan": true, "shadowsocks": true,
	"hysteria": true, "wireguard": true, "socks": true, "http": true,
}

// proxyOutbounds returns the indexes of the outbounds that lead to servers.
func proxyOutbounds(cfg map[string]any) []int {
	outbounds, _ := cfg["outbounds"].([]any)
	var indexes []int
	for i, o := range outbounds {
		ob, _ := o.(map[string]any)
		// The way to the tunnel extension's ping bridge (PingBridged) is a SOCKS outbound, not a server.
		if p, _ := ob["protocol"].(string); proxyProtocols[p] && stringOf(ob["tag"]) != pingBridgeDialTag {
			indexes = append(indexes, i)
		}
	}
	return indexes
}

// tagOutbounds returns the tags of the outbounds at indexes, naming the untagged ones.
func tagOutbounds(cfg map[string]any, indexes []int) []string {
	outbounds, _ := cfg["outbounds"].([]any)
	tags := make([]string, len(indexes))
	for n, idx := range indexes {
		ob, _ := outbounds[idx].(map[string]any)
		tag, _ := ob["tag"].(string)
		if tag == "" {
			tag = fmt.Sprintf("furk-test-%d", idx)
			ob["tag"] = tag
		}
		tags[n] = tag
	}
	return tags
}

func hasBalancers(cfg map[string]any) bool {
	routing, _ := cfg["routing"].(map[string]any)
	balancers, _ := routing["balancers"].([]any)
	return len(balancers) > 0
}

// probeURL is the URL the config's own server checks use, or fallback when it has none.
func probeURL(cfg map[string]any, fallback string) string {
	var candidates []any
	if burst, ok := cfg["burstObservatory"].(map[string]any); ok {
		if ping, ok := burst["pingConfig"].(map[string]any); ok {
			candidates = append(candidates, ping["destination"])
		}
	}
	if obs, ok := cfg["observatory"].(map[string]any); ok {
		candidates = append(candidates, obs["probeURL"], obs["probeUrl"])
	}
	for _, c := range candidates {
		s, _ := c.(string)
		if u, err := url.Parse(strings.TrimSpace(s)); err == nil && (u.Scheme == "http" || u.Scheme == "https") && u.Host != "" {
			return u.String()
		}
	}
	return fallback
}

// delayTestConfig is what a delay test runs: the servers (with pinned addresses) and, for
// auto-select, its routing, balancers and checks. No DNS: the servers' names are already resolved,
// and routing matches the test URL by its name only.
func delayTestConfig(cfg map[string]any, withBalancers bool) map[string]any {
	out := map[string]any{"log": map[string]any{"loglevel": "none"}}
	for _, key := range []string{"outbounds", "transport"} {
		if v, ok := cfg[key]; ok {
			out[key] = v
		}
	}
	if !withBalancers {
		return out
	}
	for _, key := range []string{"observatory", "burstObservatory"} {
		if v, ok := cfg[key]; ok {
			out[key] = v
		}
	}
	if routing, ok := cfg["routing"].(map[string]any); ok {
		kept := map[string]any{}
		for k, v := range routing {
			kept[k] = v
		}
		kept["domainStrategy"] = "AsIs"
		out["routing"] = kept
	}
	return out
}

func startTestInstance(cfg map[string]any) (*core.Instance, error) {
	b, err := json.Marshal(cfg)
	if err != nil {
		return nil, err
	}
	config, err := loadConfig(string(b))
	if err != nil {
		return nil, err
	}
	createMu.Lock()
	inst, err := core.New(config)
	restoreRunningLocked()
	createMu.Unlock()
	if err != nil {
		return nil, err
	}
	if err := inst.Start(); err != nil {
		_ = inst.Close()
		return nil, err
	}
	return inst, nil
}

type tagDelay struct {
	delay int64
	err   error
}

// measureTags fetches testURL through each of the outbounds named by tags, all at once in one instance.
func measureTags(cfg map[string]any, tags []string, testURL string, timeout time.Duration) ([]tagDelay, error) {
	inst, err := startTestInstance(cfg)
	if err != nil {
		return nil, err
	}
	defer inst.Close()
	results := make([]tagDelay, len(tags))
	var wg sync.WaitGroup
	for n, tag := range tags {
		wg.Add(1)
		go func(n int, tag string) {
			defer wg.Done()
			ms, err := httpDelay(inst, tag, testURL, timeout)
			results[n] = tagDelay{ms, err}
		}(n, tag)
	}
	wg.Wait()
	return results, nil
}

// httpDelay fetches testURL through inst: through the outbound tag, or by the instance's routing
// when tag is empty.
func httpDelay(inst *core.Instance, tag string, testURL string, timeout time.Duration) (int64, error) {
	return httpDelayIn(context.Background(), inst, tag, testURL, timeout)
}

// httpDelayIn is httpDelay that also ends when parent does.
func httpDelayIn(parent context.Context, inst *core.Instance, tag string, testURL string, timeout time.Duration) (int64, error) {
	// What Xray does for the request (connecting to the server, its handshake) goes on under the
	// context it was started with, and net/http's own is not cancelled when the request gives up:
	// with this one the connection to a server that never answered ends with the measurement.
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	dialCtx := ctx
	if tag != "" {
		dialCtx = session.SetForcedOutboundTagToContext(ctx, tag)
	}
	tr := &http.Transport{
		DialContext: func(_ context.Context, network, addr string) (net.Conn, error) {
			dest, err := xnet.ParseDestination(network + ":" + addr)
			if err != nil {
				return nil, err
			}
			return core.Dial(dialCtx, inst, dest)
		},
		DisableKeepAlives:   true,
		TLSHandshakeTimeout: timeout,
	}
	client := &http.Client{Transport: tr, Timeout: timeout}
	defer tr.CloseIdleConnections()

	start := time.Now()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, testURL, nil)
	if err != nil {
		return -1, err
	}
	resp, err := client.Do(req)
	if err != nil {
		return -1, err
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent && resp.StatusCode != http.StatusOK {
		return -1, fmt.Errorf("unexpected status %d", resp.StatusCode)
	}
	return time.Since(start).Milliseconds(), nil
}
