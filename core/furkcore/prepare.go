package furkcore

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"strings"
	"sync"
	"time"
)

// A start of the tunnel waits for the addresses of two sets of names: the connected server's
// (PinTunnelServers) and those of the rest of the subscription with the white list check's sites
// (ResolveServers), which only the app's pings, the servers borrowed from the subscription and the
// checks need. One after the other, the second with some fifty names, they were most of a second of
// every start, and three where the phone's DNS doesn't answer. PrepareTunnel asks for both at once, and
// a name of the second set that hasn't answered by the time the connected server's have is taken from
// what an earlier start remembered instead of holding this one up.

const (
	// How long a remembered address stands in for an answer that hasn't come.
	rememberFor = 24 * time.Hour
	// The answers get at least this long, remembered or not: what comes in time is what the next start
	// remembers.
	freshGrace = 300 * time.Millisecond
	// The phone's DNS is asked for all of them at once.
	prepareLookups = 64
)

// rememberedAddress is what a start keeps of a name for the next ones.
type rememberedAddress struct {
	Address string `json:"address"`
	// When it was looked up, in seconds.
	At int64 `json:"at"`
}

// lookupName asks the phone's own DNS for a name of the rest of the subscription, unless it was given
// or looked up a moment ago. It doesn't keep the answer: one that comes after the tunnel is up may have
// come through it. Tests replace it.
var lookupName = func(name string) (net.IP, error) {
	if ip, ok := knownLookup(name); ok {
		return ip, nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), lookupTimeout)
	defer cancel()
	addrs, err := net.DefaultResolver.LookupIP(ctx, "ip", name)
	if ip := preferredAddress(addrs); ip != nil {
		return ip, nil
	}
	if err == nil {
		err = errors.New("no address")
	}
	return nil, err
}

// lookupRun collects the answers of one PrepareTunnel until it stops listening.
type lookupRun struct {
	mu     sync.Mutex
	found  map[string]net.IP
	done   map[string]bool
	closed bool
	// Closed and replaced with every answer.
	woken chan struct{}
}

func (r *lookupRun) finish(name string, ip net.IP, err error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return
	}
	r.done[name] = true
	if err == nil && ip != nil {
		r.found[name] = ip
		cacheLookup(name, ip)
	}
	close(r.woken)
	r.woken = make(chan struct{})
}

// waiting counts the names without an answer yet, and those of them nothing is remembered of.
func (r *lookupRun) waiting(names []string, known map[string]rememberedAddress) (pending, uncovered int, woken chan struct{}) {
	r.mu.Lock()
	defer r.mu.Unlock()
	for _, name := range names {
		if r.done[name] {
			continue
		}
		pending++
		if _, ok := known[name]; !ok {
			uncovered++
		}
	}
	return pending, uncovered, r.woken
}

// stop returns the answers so far; those that come later are dropped.
func (r *lookupRun) stop() map[string]net.IP {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.closed = true
	return r.found
}

// usableRemembered parses what RememberedAddresses of an earlier start gave and keeps what is not older
// than rememberFor.
func usableRemembered(remembered string, now time.Time) map[string]rememberedAddress {
	var all map[string]rememberedAddress
	_ = json.Unmarshal([]byte(remembered), &all)
	known := map[string]rememberedAddress{}
	for name, r := range all {
		age := now.Sub(time.Unix(r.At, 0))
		// A clock set back makes it "from the future": not to be trusted either.
		if name = domainOf(name); name != "" && net.ParseIP(r.Address) != nil && age >= 0 && age <= rememberFor {
			known[name] = r
		}
	}
	return known
}

// PrepareTunnel is PinTunnelServers for raw and ResolveServers for hosts at once, before the tunnel is
// up. remembered is the "remembered" of the last answer ("" at first): a name of hosts that it has an
// address for, not older than a day, doesn't hold the start up when its lookup takes longer than the
// connected server's (and 300 ms), or fails. JSON {"config", "exclude": as PinTunnelServers gives them;
// "addresses", "subscriptionExclude": the addresses and exclude of ResolveServers; "remembered": what to
// give the next start; "note": how it went, for the log}.
func PrepareTunnel(raw string, hosts string, remembered string) string {
	started := time.Now()
	answer := struct {
		Config              string            `json:"config"`
		Exclude             []string          `json:"exclude"`
		Addresses           map[string]string `json:"addresses"`
		SubscriptionExclude []string          `json:"subscriptionExclude"`
		Remembered          string            `json:"remembered"`
		Note                string            `json:"note"`
	}{Config: raw, Exclude: []string{}, Addresses: map[string]string{}, SubscriptionExclude: []string{}}

	excluded := map[string]bool{}
	exclude := func(ip net.IP) {
		if ip != nil && !ip.IsLoopback() && !excluded[ip.String()] {
			excluded[ip.String()] = true
			answer.SubscriptionExclude = append(answer.SubscriptionExclude, ip.String())
		}
	}
	var names []string
	listed := map[string]bool{}
	for _, host := range strings.Split(hosts, ",") {
		host = strings.Trim(strings.TrimSpace(host), "[]")
		if ip := net.ParseIP(host); ip != nil {
			exclude(ip)
		} else if name := domainOf(host); name != "" && !listed[name] {
			listed[name] = true
			names = append(names, name)
		}
	}
	// The connected server's names are the pin's to look up, through the name server its config lists for
	// them: asked here as well, the phone's DNS could answer first and be what the pin takes.
	own := map[string]bool{}
	if cfg, err := parseConfig(raw); err == nil {
		for _, host := range serverHosts(cfg, proxyOutbounds(cfg)) {
			if name := domainOf(host); name != "" {
				own[name] = true
			}
		}
	}

	run := &lookupRun{found: map[string]net.IP{}, done: map[string]bool{}, woken: make(chan struct{})}
	limit := make(chan struct{}, prepareLookups)
	lookup := lookupName
	ask := func(name string) {
		go func() {
			limit <- struct{}{}
			ip, err := lookup(name)
			<-limit
			run.finish(name, ip, err)
		}()
	}
	for _, name := range names {
		if !own[name] {
			ask(name)
		}
	}
	var pinned struct {
		Config  string   `json:"config"`
		Exclude []string `json:"exclude"`
	}
	if json.Unmarshal([]byte(PinTunnelServers(raw)), &pinned) == nil && pinned.Config != "" {
		answer.Config = pinned.Config
		if pinned.Exclude != nil {
			answer.Exclude = pinned.Exclude
		}
	}
	pinTook := time.Since(started)
	// Now from what the pin has just looked up (a lookup of their own when it failed).
	for _, name := range names {
		if own[name] {
			ask(name)
		}
	}

	known := usableRemembered(remembered, started)
	deadline, grace := started.Add(resolveServersTimeout), started.Add(freshGrace)
	for {
		pending, uncovered, woken := run.waiting(names, known)
		if pending == 0 {
			break
		}
		now := time.Now()
		until := deadline
		if uncovered == 0 {
			until = grace
		}
		if !now.Before(until) {
			break
		}
		timer := time.NewTimer(until.Sub(now))
		select {
		case <-woken:
		case <-timer.C:
		}
		timer.Stop()
	}
	found := run.stop()

	keep := map[string]rememberedAddress{}
	fresh, old, missing := 0, 0, 0
	for _, name := range names {
		if ip := found[name]; ip != nil {
			fresh++
			answer.Addresses[name] = ip.String()
			keep[name] = rememberedAddress{ip.String(), started.Unix()}
			exclude(ip)
		} else if r, ok := known[name]; ok {
			old++
			answer.Addresses[name] = r.Address
			keep[name] = r
			exclude(net.ParseIP(r.Address))
		} else {
			missing++
		}
	}
	if b, err := json.Marshal(keep); err == nil {
		answer.Remembered = string(b)
	}
	answer.Note = fmt.Sprintf("the server's addresses in %d ms; %d other names in %d ms: %d answered, %d remembered, %d without an address",
		pinTook.Milliseconds(), len(names), time.Since(started).Milliseconds(), fresh, old, missing)
	b, _ := json.Marshal(answer)
	return string(b)
}
