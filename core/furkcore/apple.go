package furkcore

import (
	"encoding/json"
	"runtime/debug"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/xtls/xray-core/features/routing"
)

// Calls for the iOS app (Swift through gomobile): no error values or numbers paired with errors,
// so the Swift side gets plain strings and numbers.

// StartTunnel starts the core on the NetworkExtension TUN descriptor; it returns "" or the error.
// Auto-select's health state starts afresh with every core.
func StartTunnel(configJSON string, tunFd int32) string {
	autoSelect.reset()
	rememberRunningConfig(configJSON)
	if err := Start(configJSON, tunFd); err != nil {
		return err.Error()
	}
	mu.Lock()
	inst := instance
	mu.Unlock()
	if inst != nil {
		createMu.Lock()
		installDebugLog(inst)
		createMu.Unlock()
	}
	return ""
}

// Ping returns MeasureDelay of configJSON in milliseconds, or -1 when the server did not answer.
func Ping(configJSON string, testURL string, timeoutMs int32) int64 {
	ms, err := MeasureDelay(configJSON, testURL, timeoutMs)
	if err != nil || ms < 0 {
		return -1
	}
	return ms
}

// PingVia is Ping with every connection of the test bound to the network interface iface ("en0" for
// Wi-Fi, "pdp_ip0" for cellular). While the VPN is on, the app's own connections go into the tunnel
// and a test from the app would measure the way through the current server; a socket bound to the
// phone's own interface goes past the tunnel (iOS doesn't enforce a VPN's routes on such sockets
// unless the VPN asks it to). Testing in the tunnel extension instead is not an option: every test
// is a whole Xray instance, auto-select's one probes all its servers at once, and the extension is
// killed at about 50 MB. Empty iface: plain Ping.
func PingVia(configJSON string, testURL string, timeoutMs int32, iface string) int64 {
	if iface != "" {
		bound, err := bindInterface(configJSON, iface)
		if err != nil {
			return -1
		}
		configJSON = bound
	}
	return Ping(configJSON, testURL, timeoutMs)
}

// bindInterface sets streamSettings.sockopt.interface on every outbound of the config.
func bindInterface(configJSON string, iface string) (string, error) {
	cfg, err := parseConfig(configJSON)
	if err != nil {
		return "", err
	}
	outbounds, _ := cfg["outbounds"].([]any)
	bindOutbounds(outbounds, iface)
	b, err := json.Marshal(cfg)
	return string(b), err
}

// bindOutbounds sets streamSettings.sockopt.interface on every outbound (Xray binds with IP_BOUND_IF).
func bindOutbounds(outbounds []any, iface string) {
	for _, o := range outbounds {
		ob := asMap(o)
		if ob == nil {
			continue
		}
		stream := asMap(ob["streamSettings"])
		if stream == nil {
			stream = map[string]any{}
			ob["streamSettings"] = stream
		}
		sockopt := asMap(stream["sockopt"])
		if sockopt == nil {
			sockopt = map[string]any{}
			stream["sockopt"] = sockopt
		}
		sockopt["interface"] = iface
	}
}

// SetMemoryLimit keeps the Go heap within mb megabytes (when mb > 0) and sets the GC target
// (when gcPercent > 0): the iOS Network Extension is killed at about 50 MB.
func SetMemoryLimit(mb int32, gcPercent int32) {
	if mb > 0 {
		debug.SetMemoryLimit(int64(mb) << 20)
	}
	if gcPercent > 0 {
		debug.SetGCPercent(int(gcPercent))
	}
}

// Auto-select switches only new connections, and only after its next check (once a minute). When
// a server it was using stops answering (checked twice), or none answers at all, the app restarts
// the core so apps reconnect through a live server instead of hanging on the dead one, and starts
// the next core with the best server as the balancer's fallback. The same logic as the Android
// app's VPN service; the app itself decides whether a restart can help (there is a network) and
// how often.

type autoSelectHealth struct {
	mu sync.Mutex
	// Auto-select servers that connections of this core may be on: every one its balancers chose at a look
	// and that hasn't been lost since. The balancers' choice, not "the two fastest": a balancer with costs
	// keeps its reserve servers out of use however quick they are, and a reserve that came and went restarted
	// the core every five minutes with all traffic on another server (1.3.6 (41), a Mac's log).
	inUse []string
	// The last time all its servers were checked out of turn (RecheckServers).
	lastRecheck time.Time
}

var autoSelect autoSelectHealth

// recheckEvery spaces the checks out of turn. A check of a server that doesn't answer (all of them, under
// white lists or behind a captive Wi-Fi) leaves its connection attempt running after the check gave up: the
// observatory dials with a context that lives as long as the core. Once every 10 s that piled up hundreds of
// goroutines and tens of MB in the tunnel's extension, which iOS kills at about 50 MB.
const recheckEvery = time.Minute

func (h *autoSelectHealth) reset() {
	h.mu.Lock()
	h.inUse = nil
	h.lastRecheck = time.Time{}
	h.mu.Unlock()
}

type autoSelectResult struct {
	Restart bool   `json:"restart"`
	Best    string `json:"best"`
}

// AutoSelectCheck looks at auto-select's last checks (afterSleep: checks all servers first, the
// phone may have slept with dead connections) and returns JSON: {"restart": true when a server it
// used stopped answering or none answers, "best": the fastest server answering now, or ""}.
func AutoSelectCheck(afterSleep bool) string {
	b, _ := json.Marshal(autoSelect.check(afterSleep, observatoryChecks, balancerTargets, RecheckServers))
	return string(b)
}

// balancerTargets lists the servers the running core's balancers send new connections to now: their own
// choice, by their strategy and its costs. Not the servers of «Через VPN» (see observatoryChecks).
func balancerTargets() []string {
	mu.Lock()
	inst, balancers := instance, instanceBalancers
	mu.Unlock()
	if inst == nil {
		return nil
	}
	router, ok := inst.GetFeature(routing.RouterType()).(routing.BalancerPrincipleTarget)
	if !ok {
		return nil
	}
	var targets []string
	for _, balancer := range balancers {
		found, _ := router.GetPrincipleTarget(balancer)
		for _, tag := range found {
			if tag != "" && !strings.HasPrefix(tag, routePrefix) {
				targets = append(targets, tag)
			}
		}
	}
	return targets
}

func observatoryChecks() []serverCheck {
	status := ObservatoryStatus()
	if status == "" {
		return nil
	}
	var checks []serverCheck
	if json.Unmarshal([]byte(status), &checks) != nil {
		return nil
	}
	// Not those of the servers the addresses of «Через VPN» go through (chain.go): a few sites going through a
	// server that stopped answering is no reason to start the whole core again.
	own := checks[:0]
	for _, c := range checks {
		if !strings.HasPrefix(c.Tag, routePrefix) {
			own = append(own, c)
		}
	}
	return own
}

// check: observe gives the last checks of the servers, picks the servers the balancers choose now (nil when
// they can't tell: then the fastest that answer count, as a balancer without costs chooses).
func (h *autoSelectHealth) check(afterSleep bool, observe func() []serverCheck, picks func() []string, recheck func()) autoSelectResult {
	h.mu.Lock()
	defer h.mu.Unlock()
	if afterSleep {
		recheck()
		h.lastRecheck = time.Now()
	}
	checks := observe()
	if len(checks) == 0 {
		return autoSelectResult{}
	}
	lost := h.lost(h.inUse, checks)
	if !afterSleep && (len(lost) > 0 || !anyAlive(checks)) {
		// One failed check can be a hiccup: look again before dropping connections — but not again so soon
		// (recheckEvery); until then nothing is decided.
		if time.Since(h.lastRecheck) < recheckEvery {
			return autoSelectResult{Best: bestOf(chosen(picks(), checks), checks)}
		}
		recheck()
		h.lastRecheck = time.Now()
		if checks = observe(); len(checks) == 0 {
			return autoSelectResult{}
		}
		lost = h.lost(lost, checks)
	}
	alive := aliveByDelay(checks)
	now := chosen(picks(), checks)
	// The lost ones are told once: the restart that follows takes their connections off them.
	var inUse []string
	for _, tag := range append(h.inUse, now...) {
		if !contains(lost, tag) && !contains(inUse, tag) {
			inUse = append(inUse, tag)
		}
	}
	h.inUse = inUse
	return autoSelectResult{Restart: len(lost) > 0 || len(alive) == 0, Best: bestOf(now, checks)}
}

// chosen returns the servers that take new connections now: those of picks that answer, or, when the balancers
// can't tell their choice, the fastest one that answers.
func chosen(picks []string, checks []serverCheck) []string {
	alive := aliveByDelay(checks)
	var out []string
	for _, tag := range picks {
		for _, c := range alive {
			if c.Tag == tag {
				out = append(out, tag)
				break
			}
		}
	}
	if len(picks) == 0 && len(alive) > 0 {
		out = []string{alive[0].Tag}
	}
	return out
}

func contains(tags []string, tag string) bool {
	for _, t := range tags {
		if t == tag {
			return true
		}
	}
	return false
}

// aliveByDelay returns the servers that answer, fastest first.
func aliveByDelay(checks []serverCheck) []serverCheck {
	var alive []serverCheck
	for _, c := range checks {
		if c.Alive {
			alive = append(alive, c)
		}
	}
	sort.SliceStable(alive, func(i, j int) bool { return alive[i].Delay < alive[j].Delay })
	return alive
}

// bestOf names the server to start the next core with: the balancers' choice, or, when they have none, the
// fastest one that answers.
func bestOf(chosen []string, checks []serverCheck) string {
	if len(chosen) > 0 {
		return chosen[0]
	}
	if alive := aliveByDelay(checks); len(alive) > 0 {
		return alive[0].Tag
	}
	return ""
}

// lost returns the tags that the checks see as not answering.
func (h *autoSelectHealth) lost(tags []string, checks []serverCheck) []string {
	var lost []string
	for _, tag := range tags {
		for _, c := range checks {
			if c.Tag == tag && !c.Alive {
				lost = append(lost, tag)
				break
			}
		}
	}
	return lost
}

func anyAlive(checks []serverCheck) bool {
	for _, c := range checks {
		if c.Alive {
			return true
		}
	}
	return false
}
