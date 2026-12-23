package furkcore

import (
	"encoding/json"
	"errors"
	"net"
	"strings"
	"sync"
	"testing"
	"time"
)

type preparedAnswer struct {
	Config              string
	Exclude             []string
	Addresses           map[string]string
	SubscriptionExclude []string
	Remembered          string
	Note                string
}

// fakeLookups replaces the phone's DNS: answers by name, each after its delay; a name without an answer fails.
func fakeLookups(t *testing.T, answers map[string]string, delays map[string]time.Duration) *[]string {
	t.Helper()
	real := lookupName
	var mu sync.Mutex
	asked := []string{}
	lookupName = func(name string) (net.IP, error) {
		mu.Lock()
		asked = append(asked, name)
		mu.Unlock()
		time.Sleep(delays[name])
		if ip := net.ParseIP(answers[name]); ip != nil {
			return ip, nil
		}
		return nil, errors.New("no such host")
	}
	t.Cleanup(func() {
		lookupName = real
		lookupMu.Lock()
		lookupCache = map[string]cachedLookup{}
		lookupMu.Unlock()
	})
	return &asked
}

func prepare(t *testing.T, raw, hosts, remembered string) (preparedAnswer, time.Duration) {
	t.Helper()
	started := time.Now()
	var answer preparedAnswer
	if err := json.Unmarshal([]byte(PrepareTunnel(raw, hosts, remembered)), &answer); err != nil {
		t.Fatal(err)
	}
	return answer, time.Since(started)
}

func rememberedJSON(t *testing.T, entries map[string]rememberedAddress) string {
	t.Helper()
	b, err := json.Marshal(entries)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

const literalServer = `{"outbounds":[{"tag":"proxy","protocol":"vless","settings":{"vnext":[{"address":"198.51.100.7","port":443}]}},{"tag":"direct","protocol":"freedom"}]}`

func TestPrepareTunnelAnswersInTime(t *testing.T) {
	fakeLookups(t, map[string]string{"a.example.net": "10.0.0.1", "b.example.net": "10.0.0.2"}, nil)
	answer, took := prepare(t, literalServer, "A.example.net, 1.2.3.4, b.example.net,[2001:db8::1],127.0.0.1,a.example.net,gone.example.net", "")
	if took > time.Second {
		t.Errorf("took %v with every lookup answered at once", took)
	}
	if got := strings.Join(answer.Exclude, ","); got != "198.51.100.7" {
		t.Errorf("the server's exclude = %s", got)
	}
	if got := strings.Join(answer.SubscriptionExclude, ","); got != "1.2.3.4,2001:db8::1,10.0.0.1,10.0.0.2" {
		t.Errorf("subscription exclude = %s", got)
	}
	if len(answer.Addresses) != 2 || answer.Addresses["a.example.net"] != "10.0.0.1" || answer.Addresses["b.example.net"] != "10.0.0.2" {
		t.Errorf("addresses = %v", answer.Addresses)
	}
	var kept map[string]rememberedAddress
	if err := json.Unmarshal([]byte(answer.Remembered), &kept); err != nil {
		t.Fatal(err)
	}
	if len(kept) != 2 || kept["a.example.net"].Address != "10.0.0.1" || time.Now().Unix()-kept["a.example.net"].At > 5 {
		t.Errorf("remembered = %v", kept)
	}
	if !strings.Contains(answer.Note, "3 other names") || !strings.Contains(answer.Note, "2 answered, 0 remembered, 1 without") {
		t.Errorf("note = %s", answer.Note)
	}
	// What answered in time is there for a lookup that follows (another server chosen a moment later).
	if ip, ok := knownLookup("a.example.net"); !ok || ip.String() != "10.0.0.1" {
		t.Errorf("an answer in time is not kept: %v %v", ip, ok)
	}
}

func TestPrepareTunnelDoesNotWaitForRemembered(t *testing.T) {
	fakeLookups(t, map[string]string{"fast.example.net": "10.0.0.1", "slow.example.net": "10.0.0.99", "down.example.net": ""},
		map[string]time.Duration{"slow.example.net": 1500 * time.Millisecond})
	at := time.Now().Add(-3 * time.Hour).Unix()
	remembered := rememberedJSON(t, map[string]rememberedAddress{
		"slow.example.net": {"10.0.0.2", at},
		"down.example.net": {"10.0.0.3", at},
		"left.example.net": {"10.0.0.4", at},
	})
	answer, took := prepare(t, literalServer, "fast.example.net,slow.example.net,down.example.net", remembered)
	if took < freshGrace || took > freshGrace+500*time.Millisecond {
		t.Errorf("took %v: the answers get %v, and a remembered name no more", took, freshGrace)
	}
	want := map[string]string{"fast.example.net": "10.0.0.1", "slow.example.net": "10.0.0.2", "down.example.net": "10.0.0.3"}
	if len(answer.Addresses) != len(want) {
		t.Errorf("addresses = %v", answer.Addresses)
	}
	for name, address := range want {
		if answer.Addresses[name] != address {
			t.Errorf("%s = %s, want %s", name, answer.Addresses[name], address)
		}
	}
	if got := strings.Join(answer.SubscriptionExclude, ","); got != "10.0.0.1,10.0.0.2,10.0.0.3" {
		t.Errorf("subscription exclude = %s", got)
	}
	var kept map[string]rememberedAddress
	if err := json.Unmarshal([]byte(answer.Remembered), &kept); err != nil {
		t.Fatal(err)
	}
	// What didn't answer keeps its age, and a name the subscription has lost is forgotten.
	if len(kept) != 3 || kept["slow.example.net"] != (rememberedAddress{"10.0.0.2", at}) || kept["down.example.net"].At != at ||
		kept["fast.example.net"].At == at {
		t.Errorf("remembered = %v", kept)
	}
	// The slow answer comes after the start has gone on, maybe through the tunnel: nothing keeps it.
	time.Sleep(1500*time.Millisecond - took + 300*time.Millisecond)
	if ip, ok := knownLookup("slow.example.net"); ok {
		t.Errorf("a late answer was kept: %v", ip)
	}
}

func TestPrepareTunnelWaitsForUnknownNames(t *testing.T) {
	fakeLookups(t, map[string]string{"new.example.net": "10.0.0.5", "old.example.net": "10.0.0.6"},
		map[string]time.Duration{"new.example.net": 700 * time.Millisecond, "old.example.net": 700 * time.Millisecond})
	// Remembered too long ago to stand in for an answer.
	remembered := rememberedJSON(t, map[string]rememberedAddress{
		"old.example.net": {"10.0.0.7", time.Now().Add(-rememberFor - time.Hour).Unix()},
		"new.example.net": {"10.0.0.8", time.Now().Add(time.Hour).Unix()},
	})
	answer, took := prepare(t, literalServer, "new.example.net,old.example.net", remembered)
	if took < 700*time.Millisecond || took > 2*time.Second {
		t.Errorf("took %v: names nothing is remembered of are waited for", took)
	}
	if answer.Addresses["new.example.net"] != "10.0.0.5" || answer.Addresses["old.example.net"] != "10.0.0.6" {
		t.Errorf("addresses = %v", answer.Addresses)
	}
}

func TestPrepareTunnelGivesUpOnTime(t *testing.T) {
	fakeLookups(t, map[string]string{"stuck.example.net": "10.0.0.9"}, map[string]time.Duration{"stuck.example.net": resolveServersTimeout + 2*time.Second})
	answer, took := prepare(t, literalServer, "stuck.example.net", "garbage")
	if took < resolveServersTimeout || took > resolveServersTimeout+time.Second {
		t.Errorf("took %v, the limit is %v", took, resolveServersTimeout)
	}
	if len(answer.Addresses) != 0 || len(answer.SubscriptionExclude) != 0 || answer.Remembered != "{}" {
		t.Errorf("answer = %+v", answer)
	}
}

func TestPrepareTunnelLeavesTheServerToThePin(t *testing.T) {
	asked := fakeLookups(t, map[string]string{"other.example.net": "10.0.0.1"}, nil)
	// What the pin looks up (through the config's name server, on a phone).
	cacheLookup("own.example.net", net.ParseIP("203.0.113.5"))
	raw := `{"outbounds":[{"tag":"proxy","protocol":"vless","settings":{"vnext":[{"address":"own.example.net","port":443}]},
	  "streamSettings":{"network":"tcp","security":"tls"}},{"tag":"direct","protocol":"freedom"}]}`
	fake := lookupName
	var mu sync.Mutex
	known := []string{}
	lookupName = func(name string) (net.IP, error) {
		// The fake has no answer for the server's name: it must come from what the pin looked up.
		if ip, ok := knownLookup(name); ok {
			mu.Lock()
			known = append(known, name)
			mu.Unlock()
			return ip, nil
		}
		return fake(name)
	}
	answer, _ := prepare(t, raw, "other.example.net,own.example.net", "")
	if !strings.Contains(answer.Config, `"address":"203.0.113.5"`) || !strings.Contains(answer.Config, `"serverName":"own.example.net"`) {
		t.Errorf("config not pinned: %s", answer.Config)
	}
	if got := strings.Join(answer.Exclude, ","); got != "203.0.113.5" {
		t.Errorf("the server's exclude = %s", got)
	}
	if answer.Addresses["own.example.net"] != "203.0.113.5" || answer.Addresses["other.example.net"] != "10.0.0.1" {
		t.Errorf("addresses = %v", answer.Addresses)
	}
	// The phone's DNS was asked for the other name only.
	if got := strings.Join(*asked, ","); got != "other.example.net" {
		t.Errorf("asked = %s", got)
	}
	if got := strings.Join(known, ","); got != "own.example.net" {
		t.Errorf("taken from the pin = %s", got)
	}
	if json.Unmarshal([]byte(PrepareTunnel("not json", "", "")), &answer) != nil || answer.Config != "not json" {
		t.Errorf("a config that doesn't parse = %+v", answer)
	}
}

func TestProbeNetworkQuick(t *testing.T) {
	real := probeDNS
	defer func() { probeDNS = real }()
	// A probe the quick one didn't wait for is still on its way when the next case sets its answers.
	var mu sync.Mutex
	answers := map[string]string{"": "ok 20 мс", "en0": "ok 30 мс", "pdp_ip0": "ok 900 мс"}
	set := func(iface, answer string) {
		mu.Lock()
		answers[iface] = answer
		mu.Unlock()
	}
	probeDNS = func(server string, iface string) string {
		if server != "77.88.8.8:53" {
			t.Errorf("server = %s", server)
		}
		mu.Lock()
		answer := answers[iface]
		mu.Unlock()
		if iface == "pdp_ip0" {
			time.Sleep(900 * time.Millisecond)
		}
		return answer
	}
	probe := func(quick bool) (map[string]string, time.Duration) {
		started := time.Now()
		ask := ProbeNetworkVia
		if quick {
			ask = ProbeNetworkQuick
		}
		raw := ask("77.88.8.8", "en0, pdp_ip0")
		var result map[string]string
		if err := json.Unmarshal([]byte(raw), &result); err != nil {
			t.Fatal(err)
		}
		return result, time.Since(started)
	}
	result, took := probe(true)
	if took > 500*time.Millisecond || result["unbound"] != "ok 20 мс" || result["en0"] != "ok 30 мс" || result["pdp_ip0"] != "не ждали" {
		t.Errorf("quick: %v in %v", result, took)
	}
	result, took = probe(false)
	if took < 900*time.Millisecond || result["pdp_ip0"] != "ok 900 мс" {
		t.Errorf("full: %v in %v", result, took)
	}
	// The first interface doesn't get out: the next one decides, and is waited for.
	set("en0", "network is unreachable")
	result, took = probe(true)
	if took < 900*time.Millisecond || result["en0"] != "network is unreachable" || result["pdp_ip0"] != "ok 900 мс" {
		t.Errorf("quick without the first interface: %v in %v", result, took)
	}
	// Nor does it stop while the unbound query hasn't answered.
	set("en0", "ok 30 мс")
	set("", "i/o timeout")
	if result, took = probe(true); took < 900*time.Millisecond || result["pdp_ip0"] != "ok 900 мс" {
		t.Errorf("quick without the unbound answer: %v in %v", result, took)
	}
}
