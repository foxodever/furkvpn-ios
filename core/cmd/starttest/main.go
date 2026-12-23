// starttest is a developer tool: it starts one config of an Xray JSON subscription file the way
// the tunnel does (BuildTunnelConfig, with a SOCKS port in the place of the TUN) with some of its
// routes broken from the start, and prints what apps would see in the first minute after
// "Connected": when a connection opened at each moment gets its answer and what the checks say
// meanwhile; at the end, how long the stop took. From the Android app's tool of the same name.
//
//	go run -ldflags=-checklinkname=0 ./cmd/starttest -sub sub.json -name "Германия⚡" -break silent=proxy
//
// Ways to break a route (-break, comma separated, how=tag):
//
//	silent     the server accepts the connection and never answers (a blocked address)
//	unreach    the connection never opens (packets dropped)
//	refuse     the connection is refused at once
//	choke:N    each connection goes silent after N bytes from the server (blocking by volume)
//
// -nowait starts the way the app did before 1.3.6 (40): traffic is let in at once.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"golang.org/x/net/dns/dnsmessage"
	"golang.org/x/net/proxy"

	"furkvpn/core/furkcore"
)

const (
	socksPort = 21180
	dnsPort   = 21153
)

// relay forwards one route's connections the way it was told to break them.
type relay struct {
	target string
	port   int
	how    string
	choke  int64
	conns  atomic.Int64
	bytes  atomic.Int64
}

func newRelay(target, how string) (*relay, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	r := &relay{target: target, port: ln.Addr().(*net.TCPAddr).Port, how: how}
	if rest, ok := strings.CutPrefix(how, "choke:"); ok {
		r.how = "choke"
		r.choke, _ = strconv.ParseInt(rest, 10, 64)
	}
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go r.serve(c)
		}
	}()
	return r, nil
}

func (r *relay) serve(c net.Conn) {
	defer c.Close()
	r.conns.Add(1)
	if r.how == "silent" {
		io.Copy(io.Discard, c)
		return
	}
	up, err := net.DialTimeout("tcp", r.target, 10*time.Second)
	if err != nil {
		return
	}
	defer up.Close()
	done := make(chan struct{}, 2)
	go func() {
		io.Copy(up, c)
		done <- struct{}{}
	}()
	go func() {
		buf := make([]byte, 32*1024)
		var passed int64
		for {
			n, err := up.Read(buf)
			if n > 0 {
				if r.how == "choke" && passed+int64(n) > r.choke {
					// Neither side is told: the connection just stops carrying anything.
					io.Copy(io.Discard, up)
					select {}
				}
				passed += int64(n)
				r.bytes.Add(int64(n))
				if _, werr := c.Write(buf[:n]); werr != nil {
					break
				}
			}
			if err != nil {
				break
			}
		}
		done <- struct{}{}
	}()
	<-done
}

func must(err error) {
	if err != nil {
		fmt.Println("error:", err)
		os.Exit(1)
	}
}

type check struct {
	Tag   string `json:"tag"`
	Alive bool   `json:"alive"`
	Delay int64  `json:"delay"`
	All   int64  `json:"all"`
	Fail  int64  `json:"fail"`
}

func state() string {
	var checks []check
	json.Unmarshal([]byte(furkcore.ObservatoryStatus()), &checks)
	sort.Slice(checks, func(i, j int) bool { return checks[i].Tag < checks[j].Tag })
	var parts []string
	for _, c := range checks {
		s := "dead"
		if c.Alive {
			s = fmt.Sprintf("%dms", c.Delay)
		}
		parts = append(parts, fmt.Sprintf("%s %s (%d/%d)", c.Tag, s, c.All-c.Fail, c.All))
	}
	if len(parts) == 0 {
		parts = []string{"no checks yet"}
	}
	return strings.Join(parts, ", ")
}

type result struct {
	at   time.Duration
	kind string
	took time.Duration
	err  error
}

func main() {
	file := flag.String("sub", "", "Xray JSON subscription file (array of configs)")
	name := flag.String("name", "", "a part of the config's name")
	breaks := flag.String("break", "", "routes to break: silent=proxy,choke:16000=proxy-3")
	total := flag.Duration("for", 60*time.Second, "run time")
	wait := flag.Duration("wait", 30*time.Second, "how long a probe waits for its answer")
	bulk := flag.String("bulk", "https://speed.cloudflare.com/__down?bytes=2000000", "a download to try (empty: none)")
	logLevel := flag.String("log", "none", "Xray log level")
	rechecks := flag.Duration("recheck", 30*time.Second, "the app's round of checks (the template's interval)")
	fallback := flag.String("fallback", "", "the balancers' fallback instead of the template's (what the app sets after a restart)")
	nowait := flag.Bool("nowait", false, "let traffic in at once, as before the wait for the first route")
	flag.Parse()

	data, err := os.ReadFile(*file)
	must(err)
	var configs []map[string]any
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.UseNumber()
	must(dec.Decode(&configs))
	var cfg map[string]any
	for _, c := range configs {
		if remarks, _ := c["remarks"].(string); strings.Contains(remarks, *name) {
			cfg = c
			break
		}
	}
	if cfg == nil {
		must(fmt.Errorf("no config named %q", *name))
	}
	fmt.Println("config:", cfg["remarks"])

	how := map[string]string{}
	for _, b := range strings.Split(*breaks, ",") {
		if b = strings.TrimSpace(b); b != "" {
			mode, tag, _ := strings.Cut(b, "=")
			how[tag] = mode
		}
	}
	relays := map[string]*relay{}
	outbounds, _ := cfg["outbounds"].([]any)
	for _, o := range outbounds {
		ob, _ := o.(map[string]any)
		if protocol, _ := ob["protocol"].(string); protocol != "vless" && protocol != "vmess" && protocol != "trojan" {
			continue
		}
		settings, _ := ob["settings"].(map[string]any)
		entry := settings
		for _, key := range []string{"vnext", "servers"} {
			if list, _ := settings[key].([]any); len(list) > 0 {
				entry, _ = list[0].(map[string]any)
			}
		}
		address, _ := entry["address"].(string)
		if address == "" {
			continue
		}
		tag, _ := ob["tag"].(string)
		// What the name meant for TLS stays.
		if stream, _ := ob["streamSettings"].(map[string]any); stream != nil && net.ParseIP(address) == nil {
			for _, key := range []string{"tlsSettings", "realitySettings"} {
				if s, _ := stream[key].(map[string]any); s != nil {
					if sni, _ := s["serverName"].(string); sni == "" {
						s["serverName"] = address
					}
				}
			}
		}
		switch how[tag] {
		case "unreach":
			entry["address"], entry["port"] = "192.0.2.1", 443
		case "refuse":
			entry["address"], entry["port"] = "127.0.0.1", 1
		default:
			r, err := newRelay(net.JoinHostPort(address, fmt.Sprint(entry["port"])), how[tag])
			must(err)
			relays[tag] = r
			entry["address"], entry["port"] = "127.0.0.1", r.port
		}
		fmt.Printf("  route %-8s %s\n", tag, map[bool]string{true: "as it is", false: how[tag]}[how[tag] == ""])
	}

	// The tunnel's own config (BuildTunnelConfig), with a SOCKS port in the place of the TUN and a local
	// port for DNS questions in the place of the ones that come through it. The checks' own timer off:
	// the app makes the rounds (RecheckServers).
	if burst, _ := cfg["burstObservatory"].(map[string]any); burst != nil {
		if ping, _ := burst["pingConfig"].(map[string]any); ping != nil {
			ping["interval"] = "24h"
		}
	}
	raw, _ := json.Marshal(cfg)
	options, _ := json.Marshal(map[string]any{"logLevel": *logLevel, "routing": map[string]any{"enabled": false}, "fallback": *fallback})
	built, err := furkcore.BuildTunnelConfig(string(raw), string(options))
	must(err)
	cfg = map[string]any{}
	dec = json.NewDecoder(strings.NewReader(built))
	dec.UseNumber()
	must(dec.Decode(&cfg))
	dnsTag := "dns-out"
	inbounds, _ := cfg["inbounds"].([]any)
	for _, in := range inbounds {
		if m, _ := in.(map[string]any); m != nil && m["protocol"] == "tun" {
			m["protocol"], m["listen"], m["port"] = "socks", "127.0.0.1", socksPort
			m["settings"] = map[string]any{"auth": "noauth", "udp": true}
		}
	}
	cfg["inbounds"] = append(inbounds, map[string]any{"tag": "dns-in", "protocol": "dokodemo-door", "listen": "127.0.0.1", "port": dnsPort,
		"settings": map[string]any{"address": "172.19.0.2", "port": 53, "network": "tcp,udp"}})
	routing, _ := cfg["routing"].(map[string]any)
	rules, _ := routing["rules"].([]any)
	for _, r := range rules {
		// The tunnel's own rule for the DNS questions that come through it.
		if m, _ := r.(map[string]any); m != nil && m["port"] == "53" && fmt.Sprint(m["inboundTag"]) == "[tun-in]" {
			dnsTag, _ = m["outboundTag"].(string)
			break
		}
	}
	routing["rules"] = append([]any{map[string]any{"type": "field", "inboundTag": []any{"dns-in"}, "outboundTag": dnsTag}}, rules...)
	if *nowait {
		furkcore.SkipStartWait(true)
	}
	out, _ := json.Marshal(cfg)
	starting := time.Now()
	must(furkcore.Start(string(out), -1))
	defer func() {
		stopping := time.Now()
		furkcore.Stop()
		fmt.Printf("\ncore stopped in %d ms\n", time.Since(stopping).Milliseconds())
	}()
	begin := time.Now()
	fmt.Printf("core started in %d ms, waited for the first route: %s\n", begin.Sub(starting).Milliseconds(), furkcore.StartWait())

	// The app's rounds of checks (driveAutoSelectChecks): Xray makes the first one as it starts.
	go func() {
		for {
			time.Sleep(*rechecks)
			furkcore.RecheckServers()
		}
	}()

	var mu sync.Mutex
	var results []result
	add := func(at time.Duration, kind string, took time.Duration, err error) {
		mu.Lock()
		results = append(results, result{at, kind, took, err})
		mu.Unlock()
	}
	dialer, _ := proxy.SOCKS5("tcp", fmt.Sprintf("127.0.0.1:%d", socksPort), nil, proxy.Direct)
	get := func(kind, url string, limit time.Duration) {
		at := time.Since(begin)
		tr := &http.Transport{DisableKeepAlives: true, DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			return dialer.(proxy.ContextDialer).DialContext(ctx, network, addr)
		}}
		client := &http.Client{Transport: tr, Timeout: limit}
		start := time.Now()
		resp, err := client.Get(url)
		if err == nil {
			_, err = io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
		}
		add(at, kind, time.Since(start), err)
	}
	offsets := []time.Duration{0, 50, 100, 200, 300, 500, 750, 1000, 1500, 2000, 3000, 4000, 5000, 7000, 10000, 15000, 20000, 30000, 40000, 50000,
		60000, 75000, 90000, 105000, 120000, 150000, 180000, 210000, 240000, 270000}
	var wg sync.WaitGroup
	for _, ms := range offsets {
		off := ms * time.Millisecond
		if off >= *total {
			continue
		}
		wg.Add(2)
		time.AfterFunc(time.Until(begin.Add(off)), func() {
			go func() { defer wg.Done(); get("page", "https://www.google.com/generate_204", *wait) }()
			go func() {
				defer wg.Done()
				at := time.Since(begin)
				start := time.Now()
				err := lookup(fmt.Sprintf("p%d.wikipedia.org", time.Now().UnixNano()%100_000_000), *wait)
				add(at, "dns", time.Since(start), err)
			}()
		})
	}
	if *bulk != "" {
		for _, off := range []time.Duration{2 * time.Second, 12 * time.Second, 35 * time.Second} {
			if off >= *total {
				continue
			}
			wg.Add(1)
			time.AfterFunc(time.Until(begin.Add(off)), func() { defer wg.Done(); get("download", *bulk, *wait) })
		}
	}

	last := ""
	for time.Since(begin) < *total {
		if s := state(); s != last {
			fmt.Printf("%6.2fs  %s\n", time.Since(begin).Seconds(), s)
			last = s
		}
		time.Sleep(50 * time.Millisecond)
	}
	wg.Wait()

	mu.Lock()
	sort.Slice(results, func(i, j int) bool {
		if results[i].kind != results[j].kind {
			return results[i].kind > results[j].kind
		}
		return results[i].at < results[j].at
	})
	fmt.Println("\nopened at  ->  answer")
	for _, r := range results {
		outcome := fmt.Sprintf("after %5.2fs (at %5.2fs)", r.took.Seconds(), (r.at + r.took).Seconds())
		if r.err != nil {
			outcome = fmt.Sprintf("NONE in %5.2fs: %s", r.took.Seconds(), short(r.err))
		}
		fmt.Printf("  %-8s %6.2fs  ->  %s\n", r.kind, r.at.Seconds(), outcome)
	}
	mu.Unlock()
	var tags []string
	for tag := range relays {
		tags = append(tags, tag)
	}
	sort.Strings(tags)
	fmt.Println("\nconnections and bytes from the server, by route:")
	for _, tag := range tags {
		fmt.Printf("  %-8s %3d connections, %d KB\n", tag, relays[tag].conns.Load(), relays[tag].bytes.Load()/1024)
	}
}

func short(err error) string {
	s := err.Error()
	if i := strings.LastIndex(s, ": "); i >= 0 {
		s = s[i+2:]
	}
	if len(s) > 60 {
		s = s[:60]
	}
	return s
}

// lookup asks the config's DNS the way Android does: one UDP query.
func lookup(name string, wait time.Duration) error {
	conn, err := net.Dial("udp", fmt.Sprintf("127.0.0.1:%d", dnsPort))
	if err != nil {
		return err
	}
	defer conn.Close()
	msg := dnsmessage.Message{
		Header:    dnsmessage.Header{ID: uint16(time.Now().UnixNano()), RecursionDesired: true},
		Questions: []dnsmessage.Question{{Name: dnsmessage.MustNewName(name + "."), Type: dnsmessage.TypeA, Class: dnsmessage.ClassINET}},
	}
	packed, err := msg.Pack()
	if err != nil {
		return err
	}
	conn.SetDeadline(time.Now().Add(wait))
	if _, err := conn.Write(packed); err != nil {
		return err
	}
	buf := make([]byte, 1500)
	n, err := conn.Read(buf)
	if err != nil {
		return err
	}
	var reply dnsmessage.Message
	return reply.Unpack(buf[:n])
}
