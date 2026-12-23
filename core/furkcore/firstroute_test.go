package furkcore

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"golang.org/x/net/proxy"
)

// silentServer accepts connections and never answers them, until the test ends.
func silentServer(t *testing.T) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() {
		var held []net.Conn
		for {
			c, err := ln.Accept()
			if err != nil {
				for _, c := range held {
					c.Close()
				}
				return
			}
			held = append(held, c)
		}
	}()
	return ln.Addr().String()
}

func freePort(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	return ln.Addr().(*net.TCPAddr).Port
}

// withInbound is config with a SOCKS port for the test to send its traffic through.
func withInbound(config string, port int) string {
	return strings.Replace(config, "{", fmt.Sprintf(`{"log": {"loglevel": "none"},
	  "inbounds": [{"tag": "in", "protocol": "socks", "listen": "127.0.0.1", "port": %d, "settings": {"auth": "noauth"}}],`, port), 1)
}

// through fetches url through the SOCKS port, waiting no longer than limit.
func through(port int, url string, limit time.Duration) error {
	dialer, err := proxy.SOCKS5("tcp", fmt.Sprintf("127.0.0.1:%d", port), nil, proxy.Direct)
	if err != nil {
		return err
	}
	tr := &http.Transport{DisableKeepAlives: true, DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
		return dialer.(proxy.ContextDialer).DialContext(ctx, network, addr)
	}}
	defer tr.CloseIdleConnections()
	resp, err := (&http.Client{Transport: tr, Timeout: limit}).Get(url)
	if err != nil {
		return err
	}
	resp.Body.Close()
	return nil
}

func lastWait(t *testing.T) startWait {
	t.Helper()
	var w startWait
	if err := json.Unmarshal([]byte(StartWait()), &w); err != nil {
		t.Fatal(err)
	}
	return w
}

func shortWait(t *testing.T, d time.Duration) {
	t.Helper()
	old := firstRouteWait
	firstRouteWait = d
	t.Cleanup(func() { firstRouteWait = old })
}

// The fallback route swallows what it is sent and the other one works. What is sent the moment the
// start is over goes to the route that answered, not to the fallback nobody had checked.
func TestStartLetsTrafficInWhenARouteHasAnswered(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	defer srv.Close()
	port := freePort(t)
	if err := Start(withInbound(autoSelectConfig(silentServer(t), srv.URL), port), -1); err != nil {
		t.Fatal(err)
	}
	defer Stop()
	if w := lastWait(t); w.Balancer != "Home_Balancer" || w.Route != "proxy-2" || w.Ms > 2000 {
		t.Fatalf("waited %+v", w)
	}
	if err := through(port, srv.URL, 2*time.Second); err != nil {
		t.Fatalf("the first request after the start: %v", err)
	}
}

// The app counts its traffic by the inbounds: those of an inbound added after the wait count too.
func TestInboundsAddedAfterTheWaitCountTheirTraffic(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.Write(make([]byte, 4096)) }))
	defer srv.Close()
	port := freePort(t)
	config := strings.Replace(withInbound(autoSelectConfig(silentServer(t), srv.URL), port), "{",
		`{"stats": {}, "policy": {"system": {"statsInboundUplink": true, "statsInboundDownlink": true}},`, 1)
	if err := Start(config, -1); err != nil {
		t.Fatal(err)
	}
	defer Stop()
	if w := lastWait(t); w.Route != "proxy-2" {
		t.Fatalf("waited %+v", w)
	}
	if err := through(port, srv.URL, 2*time.Second); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(2 * time.Second)
	for QueryStats("inbound>>>in>>>traffic>>>downlink", false) < 4096 {
		if time.Now().After(deadline) {
			t.Fatalf("counted %d bytes down, %d up", QueryStats("inbound>>>in>>>traffic>>>downlink", false), QueryStats("inbound>>>in>>>traffic>>>uplink", false))
		}
		time.Sleep(20 * time.Millisecond)
	}
	if up := QueryStats("inbound>>>in>>>traffic>>>uplink", false); up <= 0 {
		t.Fatalf("counted %d bytes up", up)
	}
}

// The same start without the wait is what it used to be: the first request goes to the fallback and
// gets no answer. That is what the wait is for.
func TestStartWithoutTheWaitSendsTheFirstRequestToTheFallback(t *testing.T) {
	shortWait(t, 0)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	defer srv.Close()
	port := freePort(t)
	if err := Start(withInbound(autoSelectConfig(silentServer(t), srv.URL), port), -1); err != nil {
		t.Fatal(err)
	}
	defer Stop()
	if w := lastWait(t); w.Balancer != "" {
		t.Fatalf("waited %+v with the wait off", w)
	}
	if err := through(port, srv.URL, time.Second); err == nil {
		t.Skip("the checks were quicker than the request: nothing to show")
	}
}

// No route answers: the start goes on after its limit, with the inbounds, the way it always did.
func TestStartGoesOnWhenNoRouteAnswers(t *testing.T) {
	shortWait(t, 400*time.Millisecond)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { time.Sleep(10 * time.Second) }))
	defer srv.CloseClientConnections()
	port := freePort(t)
	began := time.Now()
	if err := Start(withInbound(autoSelectConfig(silentServer(t), srv.URL), port), -1); err != nil {
		t.Fatal(err)
	}
	defer Stop()
	if took := time.Since(began); took < 400*time.Millisecond || took > 3*time.Second {
		t.Fatalf("the start took %v", took)
	}
	if w := lastWait(t); w.Balancer != "Home_Balancer" || w.Route != "" {
		t.Fatalf("waited %+v", w)
	}
	c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), time.Second)
	if err != nil {
		t.Fatalf("the inbound is not there after the wait: %v", err)
	}
	c.Close()
}

// A stop that comes while a start waits for its first route doesn't wait with it.
func TestStopEndsAStartsWaitForItsFirstRoute(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { time.Sleep(10 * time.Second) }))
	defer srv.CloseClientConnections()
	config := withInbound(autoSelectConfig(silentServer(t), srv.URL), freePort(t))
	started := make(chan error, 1)
	began := time.Now()
	go func() { started <- Start(config, -1) }()
	time.Sleep(200 * time.Millisecond)
	if err := Stop(); err != nil {
		t.Fatal(err)
	}
	if err := <-started; err != nil {
		t.Fatal(err)
	}
	if took := time.Since(began); took > time.Second {
		t.Fatalf("the start and the stop took %v of a wait of %v", took, firstRouteWait)
	}
	if IsRunning() {
		t.Fatal("a core is left after the stop")
	}
}

// The tunnel's extension says a stop is coming before it gets to stopping the core: a start under way
// goes on, and one that comes after doesn't wait.
func TestSkipStartWait(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { time.Sleep(10 * time.Second) }))
	defer srv.CloseClientConnections()
	t.Cleanup(func() { SkipStartWait(false) })
	for _, before := range []bool{false, true} {
		config := withInbound(autoSelectConfig(silentServer(t), srv.URL), freePort(t))
		if before {
			SkipStartWait(true)
		} else {
			time.AfterFunc(200*time.Millisecond, func() { SkipStartWait(true) })
		}
		began := time.Now()
		if err := Start(config, -1); err != nil {
			t.Fatal(err)
		}
		took := time.Since(began)
		Stop()
		SkipStartWait(false)
		if took > time.Second {
			t.Fatalf("told before the start %v: the start took %v of a wait of %v", before, took, firstRouteWait)
		}
	}
}

// One server, no auto-select: nothing to wait for.
func TestStartDoesNotWaitWithoutAutoSelect(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	defer srv.Close()
	port := freePort(t)
	began := time.Now()
	if err := Start(withInbound(`{"outbounds": [{"tag": "proxy", "protocol": "freedom"}]}`, port), -1); err != nil {
		t.Fatal(err)
	}
	defer Stop()
	if took := time.Since(began); took > time.Second {
		t.Fatalf("the start took %v", took)
	}
	if w := lastWait(t); w.Balancer != "" || w.Ms != 0 {
		t.Fatalf("waited %+v", w)
	}
	if err := through(port, srv.URL, 2*time.Second); err != nil {
		t.Fatal(err)
	}
}

// An inbound that cannot start (its port is taken) fails the start as before, and leaves no core.
func TestStartFailsWhenAnInboundCannotStartAfterTheWait(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	defer srv.Close()
	taken, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer taken.Close()
	config := autoSelectConfig(silentServer(t), srv.URL)
	if err := Start(withInbound(config, taken.Addr().(*net.TCPAddr).Port), -1); err == nil {
		Stop()
		t.Fatal("started on a taken port")
	}
	if IsRunning() {
		t.Fatal("a core is left after the failed start")
	}
	port := freePort(t)
	if err := Start(withInbound(config, port), -1); err != nil {
		t.Fatalf("the next start: %v", err)
	}
	defer Stop()
	if err := through(port, srv.URL, 2*time.Second); err != nil {
		t.Fatal(err)
	}
}

func TestMainBalancer(t *testing.T) {
	parse := func(s string) map[string]any {
		var cfg map[string]any
		if err := json.Unmarshal([]byte(s), &cfg); err != nil {
			t.Fatal(err)
		}
		return cfg
	}
	checks := `"burstObservatory": {"subjectSelector": ["proxy"]}`
	cases := []struct{ name, config, want string }{
		{"the balancer of the rule the template ends with", `{` + checks + `, "routing": {
		  "balancers": [{"tag": "TG"}, {"tag": "Super"}, {"tag": "xroute1-Home"}],
		  "rules": [{"type": "field", "balancerTag": "xroute1-Home", "domain": ["a.example"]}, {"type": "field", "balancerTag": "Super", "port": "443", "network": "tcp"},
		    {"type": "field", "outboundTag": "direct", "protocol": ["bittorrent"]}, {"type": "field", "balancerTag": "TG", "ip": ["1.1.1.1"]},
		    {"type": "field", "balancerTag": "Super", "network": "tcp,udp"}]}}`, "Super"},
		{"everything goes to one server, some addresses to a balancer", `{` + checks + `, "routing": {
		  "balancers": [{"tag": "xroute1-Super"}],
		  "rules": [{"type": "field", "balancerTag": "xroute1-Super", "domain": ["a.example"]}, {"type": "field", "outboundTag": "proxy", "network": "tcp,udp"}]}}`, ""},
		{"a bypass a chain dials through", `{` + checks + `, "routing": {
		  "balancers": [{"tag": "Via"}],
		  "rules": [{"type": "field", "balancerTag": "Via", "inboundTag": ["loop"]}, {"type": "field", "outboundTag": "proxy", "network": "tcp,udp"}]}}`, ""},
		{"rules with conditions after the last one that takes everything", `{` + checks + `, "routing": {
		  "balancers": [{"tag": "B"}, {"tag": "Other"}],
		  "rules": [{"type": "field", "balancerTag": "B", "network": "tcp,udp"}, {"type": "field", "balancerTag": "Other", "port": "53"}]}}`, "B"},
		{"no checks to choose by", `{"routing": {"balancers": [{"tag": "B"}], "rules": [{"balancerTag": "B", "network": "tcp"}]}}`, ""},
		{"checks of nothing", `{"burstObservatory": {"subjectSelector": []}, "routing": {"balancers": [{"tag": "B"}], "rules": [{"balancerTag": "B"}]}}`, ""},
		{"the plain observatory", `{"observatory": {"subjectSelector": ["proxy"]}, "routing": {"balancers": [{"tag": "B"}], "rules": [{"balancerTag": "B"}]}}`, "B"},
		{"a balancer the config does not have", `{` + checks + `, "routing": {"balancers": [{"tag": "B"}],
		  "rules": [{"balancerTag": "B"}, {"balancerTag": "gone"}]}}`, ""},
		{"one server", `{"outbounds": [{"tag": "proxy"}], "routing": {"rules": [{"outboundTag": "proxy"}]}}`, ""},
		{"no rules", `{` + checks + `, "routing": {"balancers": [{"tag": "B"}]}}`, ""},
	}
	for _, c := range cases {
		if got := mainBalancer(parse(c.config)); got != c.want {
			t.Errorf("%s: %q, want %q", c.name, got, c.want)
		}
	}
}
