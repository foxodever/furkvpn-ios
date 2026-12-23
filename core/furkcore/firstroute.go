package furkcore

import (
	"context"
	"encoding/json"
	"sync/atomic"
	"time"

	"github.com/xtls/xray-core/app/observatory"
	"github.com/xtls/xray-core/core"
	"github.com/xtls/xray-core/features/extension"
	"github.com/xtls/xray-core/features/routing"
)

// An auto-select config (a server with several routes, a list of servers) sends everything to its
// balancer's fallback until the first of its checks answers, and the phone opens its connections
// the moment the tunnel is up: the ones of the first tenths of a second, and the one connection the
// template's DNS (DoH) keeps for all its queries, went to a route nobody had checked. With the
// fallback route blocked they got no answer at all, and Xray waited for that DNS connection for
// three minutes: every name took four seconds to resolve all that time, on a VPN that showed
// "connected" and had two working routes.
//
// So the core starts without its inbounds, the checks start with it as they always did, and the
// inbounds are added when the balancer has made its first choice: what the phone sent meanwhile
// waits in the tunnel and goes to a route that has just answered. Nothing else changes: the
// balancer goes on choosing by its own rules as the other answers come.

// firstRouteWait is how long a start waits for that choice. With no route answering in this time
// the start goes on as it used to, through the fallback: a variable for the tests.
var firstRouteWait = 3 * time.Second

const firstRoutePoll = 20 * time.Millisecond

// startWait is what the last start waited for, for the app's log.
type startWait struct {
	// The balancer waited for; empty when the config has none to wait for.
	Balancer string `json:"balancer,omitempty"`
	// What it chose; empty when the wait ended without a choice.
	Route string `json:"route,omitempty"`
	Ms    int64  `json:"ms"`
}

var lastStartWait startWait

// A stop doesn't wait for a start's first route: Stop takes the lock a waiting Start holds, and the
// tunnel's extension stops the core on the queue it starts it on, so it says the stop is coming before
// it gets there (SkipStartWait).
var (
	stopsWaiting atomic.Int32
	noStartWait  atomic.Bool
)

func startWaitOff() bool {
	return noStartWait.Load() || stopsWaiting.Load() > 0
}

// SkipStartWait ends the wait of a Start under way and keeps later ones from waiting (true: the tunnel
// is being stopped), until a new tunnel takes it back (false).
func SkipStartWait(skip bool) {
	noStartWait.Store(skip)
}

// StartWait tells what the last Start waited for before it let traffic in, as JSON:
// {"balancer": …, "route": …, "ms": …}; no balancer: nothing to wait for, no route: none answered.
func StartWait() string {
	mu.Lock()
	defer mu.Unlock()
	b, _ := json.Marshal(lastStartWait)
	return string(b)
}

// mainBalancer is the balancer everything that no other rule took goes to (the rule a template ends
// with), when the config has checks for it to choose by; empty otherwise. A balancer only some
// addresses go to (a server of the user's own rules, a bypass a chain dials through) is not waited
// for: with it down, every start would take the whole wait.
func mainBalancer(cfg map[string]any) string {
	burst, _ := cfg["burstObservatory"].(map[string]any)
	plain, _ := cfg["observatory"].(map[string]any)
	if len(stringList(burst["subjectSelector"])) == 0 && len(stringList(plain["subjectSelector"])) == 0 {
		return ""
	}
	known := map[string]bool{}
	for _, tag := range balancerTags(cfg) {
		known[tag] = true
	}
	routingSection, _ := cfg["routing"].(map[string]any)
	rules, _ := routingSection["rules"].([]any)
	for i := len(rules) - 1; i >= 0; i-- {
		rule, _ := rules[i].(map[string]any)
		if !catchesAll(rule) {
			continue
		}
		if tag, _ := rule["balancerTag"].(string); known[tag] {
			return tag
		}
		return ""
	}
	return ""
}

// catchesAll reports whether a routing rule takes whatever reaches it: no condition but the network.
func catchesAll(rule map[string]any) bool {
	if rule == nil {
		return false
	}
	for key := range rule {
		switch key {
		case "type", "network", "balancerTag", "outboundTag", "ruleTag":
		default:
			return false
		}
	}
	return rule["balancerTag"] != nil || rule["outboundTag"] != nil
}

// waitForRoute waits until balancer has a server to send traffic to, for limit at most, and returns
// its choice. It gives up at once when the balancer cannot tell what it chooses, and when every
// server of the checks has been tried and none answered.
func waitForRoute(inst *core.Instance, cfg map[string]any, balancer string, limit time.Duration) string {
	router, ok := inst.GetFeature(routing.RouterType()).(routing.BalancerPrincipleTarget)
	if !ok {
		return ""
	}
	observer, _ := inst.GetFeature(extension.ObservatoryType()).(extension.Observatory)
	checked := checkedServers(inst, cfg)
	deadline := time.Now().Add(limit)
	for {
		// The tunnel is on its way down: nothing to let in.
		if startWaitOff() {
			return ""
		}
		targets, err := router.GetPrincipleTarget(balancer)
		if err != nil {
			return ""
		}
		for _, tag := range targets {
			if tag != "" {
				return tag
			}
		}
		if observer != nil && len(checked) > 0 && noneAnswered(observer, checked) {
			return ""
		}
		if !time.Now().Before(deadline) {
			return ""
		}
		time.Sleep(firstRoutePoll)
	}
}

// noneAnswered reports whether every one of tags has a result and none of them is alive.
func noneAnswered(observer extension.Observatory, tags []string) bool {
	msg, err := observer.GetObservation(context.Background())
	if err != nil {
		return false
	}
	result, _ := msg.(*observatory.ObservationResult)
	if result == nil {
		return false
	}
	dead := map[string]bool{}
	for _, s := range result.Status {
		if s.Alive {
			return false
		}
		dead[s.OutboundTag] = true
	}
	for _, tag := range tags {
		if !dead[tag] {
			return false
		}
	}
	return true
}

// balancerTags lists the tags of the config's balancers.
func balancerTags(cfg map[string]any) []string {
	routingSection, _ := cfg["routing"].(map[string]any)
	balancers, _ := routingSection["balancers"].([]any)
	var tags []string
	for _, b := range balancers {
		balancer, _ := b.(map[string]any)
		if tag, _ := balancer["tag"].(string); tag != "" {
			tags = append(tags, tag)
		}
	}
	return tags
}

func stringList(v any) []string {
	list, _ := v.([]any)
	var out []string
	for _, item := range list {
		if s, ok := item.(string); ok {
			out = append(out, s)
		}
	}
	return out
}
