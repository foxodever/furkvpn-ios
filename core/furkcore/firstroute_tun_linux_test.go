//go:build linux

package furkcore

import (
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"testing"
	"time"
)

// The wait for the first route on a TUN device, as the tunnel has it: the device is there from the
// start, the core takes it only when a route has answered, and what was sent into it meanwhile gets
// its answer. Then the stop, with connections open through the tunnel. In a network namespace of its
// own, like TestQuicThroughTheTunnel:
//
//	unshare -n sh -c 'ip link set lo up && FURK_TUN_TEST=1 go test ./furkcore -run TestTheTunnelComesInAfterTheWait -v'
func TestTheTunnelComesInAfterTheWait(t *testing.T) {
	if os.Getenv("FURK_TUN_TEST") == "" {
		t.Skip("needs a network namespace of its own: see the comment above")
	}
	interfaces, err := net.Interfaces()
	if err != nil {
		t.Fatal(err)
	}
	for _, i := range interfaces {
		if i.Name != "lo" {
			t.Skip("not a network namespace of its own: there is " + i.Name)
		}
	}
	// The site: answers a request at once, and keeps a connection that asks for /hold.
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/hold" {
			w.WriteHeader(http.StatusOK)
			w.(http.Flusher).Flush()
			<-r.Context().Done()
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}))
	defer srv.CloseClientConnections()
	// The route that works takes everything to the site, whatever address the tunnel was asked for.
	site := strings.TrimPrefix(srv.URL, "http://")
	raw := strings.Replace(autoSelectConfig(silentServer(t), srv.URL),
		`{"tag": "proxy-2", "protocol": "freedom"}`, `{"tag": "proxy-2", "protocol": "freedom", "settings": {"redirect": "`+site+`"}}`, 1)
	if !strings.Contains(raw, `"redirect"`) {
		t.Fatal("the config has no route to change")
	}
	built, err := BuildTunnelConfig(raw, `{"logLevel": "none", "routing": {"enabled": false}}`)
	if err != nil {
		t.Fatal(err)
	}
	fd := newTestTun(t)
	defer func() { _ = exec.Command("ip", "link", "del", tunTestName).Run() }()

	// Sent before the core is there at all: it waits in the device.
	early := make(chan error, 1)
	go func() { early <- fetchThroughTun("/", 5*time.Second) }()
	time.Sleep(100 * time.Millisecond)

	began := time.Now()
	if msg := StartTunnel(built, fd); msg != "" {
		t.Fatal(msg)
	}
	w := lastWait(t)
	t.Logf("the start took %v, waited %+v", time.Since(began).Round(time.Millisecond), w)
	if w.Balancer != "Home_Balancer" || w.Route != "proxy-2" {
		Stop()
		t.Fatalf("waited %+v", w)
	}
	if err := <-early; err != nil {
		Stop()
		t.Fatalf("the request sent before the start: %v", err)
	}
	if err := fetchThroughTun("/", 2*time.Second); err != nil {
		Stop()
		t.Fatalf("a request after the start: %v", err)
	}
	if down := QueryStats("inbound>>>"+tunTag+">>>traffic>>>downlink", false); down <= 0 {
		t.Errorf("the tunnel counted %d bytes down", down)
	}

	// A stop with connections open through the tunnel.
	const open = 100
	var held []net.Conn
	for n := 0; n < open; n++ {
		c, err := net.DialTimeout("tcp4", net.JoinHostPort(tunTestSite, "80"), 2*time.Second)
		if err != nil {
			t.Fatalf("connection %d through the tunnel: %v", n, err)
		}
		held = append(held, c)
		fmt.Fprintf(c, "GET /hold HTTP/1.1\r\nHost: site\r\n\r\n")
	}
	for n, c := range held {
		_ = c.SetReadDeadline(time.Now().Add(2 * time.Second))
		if _, err := c.Read(make([]byte, 1)); err != nil {
			t.Fatalf("connection %d got no answer through the tunnel: %v", n, err)
		}
	}
	stopping := time.Now()
	if err := Stop(); err != nil {
		t.Errorf("stop: %v", err)
	}
	took := time.Since(stopping)
	t.Logf("the stop with %d connections open took %v", open, took.Round(time.Millisecond))
	if took > time.Second {
		t.Errorf("the stop took %v", took)
	}
	for _, c := range held {
		_ = c.Close()
	}
}

// fetchThroughTun asks the site through the tunnel's device: an address only the device leads to.
func fetchThroughTun(path string, limit time.Duration) error {
	tr := &http.Transport{DisableKeepAlives: true}
	defer tr.CloseIdleConnections()
	resp, err := (&http.Client{Transport: tr, Timeout: limit}).Get("http://" + net.JoinHostPort(tunTestSite, strconv.Itoa(80)) + path)
	if err != nil {
		return err
	}
	_, _ = io.Copy(io.Discard, resp.Body)
	return resp.Body.Close()
}
