//go:build linux

package furkcore

import (
	"encoding/hex"
	"encoding/json"
	"io"
	"net"
	"os"
	"os/exec"
	"strconv"
	"sync"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

// The whole way of a site's QUIC through the tunnel: a TUN device of this test's own, the core on it, a
// browser's first packet with the site's name and its repeats without one, and what of that reaches the
// connected server. It needs a network namespace of its own, where nothing of the machine's network is
// touched (it is skipped anywhere else):
//
//	unshare -n sh -c 'ip link set lo up && FURK_TUN_TEST=1 go test ./furkcore -run TestQuicThroughTheTunnel -v'

// A QUIC version 1 Initial packet of a client that opens "quic.example" (quic-go, the whole greeting in it).
const quicInitialOfQuicExample = "" +
	"c7000000010d39faec44309afaa69ae8b6e812000044e97fa75a9e3461d1dca70525f186835bac3f0b05ce8e233d9d7760ed47938b1ecc5a45940203" +
	"581ce09c63d8019e74ea5eee8d2191133cfba5e79b013e5c502906e13abfb5751879ebf72a0d1114ba2c0221bee994e51a48353e5f0fe86781937d91" +
	"3570b95b187c0df6d381c5d5ccd5908baf51daa381b3fb920fd35119bd119de0dbbc1cc650e8f212d63d6034b8875d98e8075a84d2da0d900ddf34b3" +
	"797fff9fc45183b7170324d02a46ee0bd19e239211118c06a954568a375f5003e56cc08fd79026e5d573ff63637fe32e226f43505e6837022152bf67" +
	"1d226f42be875b830dc215082f25b590aaad75fe83fae67f5bdf7de0fd0b96a02f4deb7150f8c9f200ae4e36179d97e5e8b4e1c4c25f27dcc0a477b8" +
	"485dd5cab94e3404b0ff7a4791ecd53c5736f73cd84c14bec5b93315abb1400f979f8e8959f14950a6c4537e63ce0215b3c810fe1a9d789dfc336cd6" +
	"bce1745a27bb4e1203a8d34e221ff941910d37f8194c7c2f101842c30ed506b1bca14ae8f142c7201cb2b712068d0435abafcf019f396965f46d85bb" +
	"65b9a581a55bbe9e726b18092daf3b727733dc97eacab4ed1509563b6e3400979d340c506909becb461cca609f3b1c1599c6b718b82b7a4b6ff7e119" +
	"b17020abd19e9d88e2d8134fade85be84a9bb93805d228a1370fee98728369a2f2722fd72f35bd5969958a3dc4d57b7d3580f3e7343aa88b90214d2b" +
	"bb339254a5876804574b8790ccbca79743a8ac2b0e548fade5388477e09f64c8c760f4aaa2ddb1d5a74799f4dda5464c174c24a32f0f5c4f30921c90" +
	"151884bac9db586099fa5487f3562e88b11ddcf79e04ef6521356b3d40662fbdb9dfbece36700a1d325f403e16c4195830f010773e12b470a16aec5c" +
	"2273c9fcaebadbc903dea04a766a243cfa0473c7c42d36098496e9b23d763e11b9b7cb4392f9cb46f26c0a1672e4afb1e504fb3d6721a2860d0994c4" +
	"c2926e54b28fd8ae04fa51a677be65376ca7ac1ab30b165ed893ea0aa8a8df9dea57653bcfc87329b33b11cd36ff3f6e10ced26bb60aff4e53d11307" +
	"142400aca5a6d040aef66629e2f4046a5821ead106e86f35abc99836041bde208cfb422a9035671bb72b2a45bc21500b2aeee6381a7a45268101ac82" +
	"684ed6f4108f063fe86beb736bf42488a5a1b911efa2b06188fed5246e8c22a955ceaa04b80fc70597bda78a4dc5c648c9772755278b5c14c27aafaf" +
	"476da0174cb3c4ea250284b502e316d28cd46b70c3c9ff0ae771ac798d1b57982f67c583e1e7aa8d3bd63367cede7a11705d058f64b3b9662e4a3d77" +
	"d1e7de8cf6ba74de427438eeb01b4fa971b43097928e1838aae469d01f56738da9e8c283d7280d30bd612ff5565465b28269ad80a63e9b327d348da0" +
	"edacdf68d021bd27f5bca569c76234b6c95ce8cff59144a22888046af70100fdbb7d5530725f64821ae2d80c83bae3614bc8a9d332fb618a147cdabb" +
	"efd58743dc9e6e561ed93da58575b95d44725f054b8b862db352db54c1f3ca55c005fbace8781ef5c67112cde0d37d60b9a6055ae77e12ba8635fee2" +
	"fb99532a3e22d827ceca9a76f318e1b94079ceb7e1fe8e79ad81b56e20e4b47420ef344aa5b2d94199ac3e3327d8b6f3a02e661d4c3882a81170be64" +
	"f0fa0702693f329191d6b1cc2029ebc21ea85bc6e4d86c6c83fcf5cd35fc92daf6d548cf11cb649eae7a858a4a316a022a4080c7490537761efbbef0" +
	"ad93d3621112d6c2aac0e3beb95fa121252d8d16"

const (
	tunTestName   = "tun0"
	tunTestSource = "10.99.0.1"
	tunTestSite   = "198.18.0.1"
)

// udpSocks is the connected server: a SOCKS5 proxy that only counts the UDP packets it is asked to carry.
type udpSocks struct {
	tcp net.Listener
	udp *net.UDPConn
	mu  sync.Mutex
	got int
}

func newUDPSocks(t *testing.T) *udpSocks {
	t.Helper()
	tcp, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	udp, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	s := &udpSocks{tcp: tcp, udp: udp}
	t.Cleanup(func() { _ = tcp.Close(); _ = udp.Close() })
	go func() {
		for {
			conn, err := tcp.Accept()
			if err != nil {
				return
			}
			go s.serve(conn)
		}
	}()
	go func() {
		buf := make([]byte, 4096)
		for {
			if _, _, err := udp.ReadFromUDP(buf); err != nil {
				return
			}
			s.mu.Lock()
			s.got++
			s.mu.Unlock()
		}
	}()
	return s
}

func (s *udpSocks) port() int { return s.tcp.Addr().(*net.TCPAddr).Port }

func (s *udpSocks) packets() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.got
}

// serve answers "no password" and, to a UDP ASSOCIATE, with the port the packets go to.
func (s *udpSocks) serve(conn net.Conn) {
	defer conn.Close()
	head := make([]byte, 2)
	if _, err := io.ReadFull(conn, head); err != nil {
		return
	}
	if _, err := io.ReadFull(conn, make([]byte, int(head[1]))); err != nil {
		return
	}
	_, _ = conn.Write([]byte{5, 0})
	request := make([]byte, 4)
	if _, err := io.ReadFull(conn, request); err != nil {
		return
	}
	size := 0
	switch request[3] {
	case 1:
		size = 4
	case 4:
		size = 16
	case 3:
		length := make([]byte, 1)
		if _, err := io.ReadFull(conn, length); err != nil {
			return
		}
		size = int(length[0])
	}
	if _, err := io.ReadFull(conn, make([]byte, size+2)); err != nil {
		return
	}
	port := s.udp.LocalAddr().(*net.UDPAddr).Port
	_, _ = conn.Write([]byte{5, 0, 0, 1, 127, 0, 0, 1, byte(port >> 8), byte(port)})
	// The association lives as long as this connection.
	_, _ = io.Copy(io.Discard, conn)
}

// newTestTun makes the TUN device the kernel sends the site's packets into, and returns its descriptor.
func newTestTun(t *testing.T) int32 {
	t.Helper()
	fd, err := unix.Open("/dev/net/tun", unix.O_RDWR|unix.O_CLOEXEC, 0)
	if err != nil {
		t.Fatal(err)
	}
	ifr, err := unix.NewIfreq(tunTestName)
	if err != nil {
		t.Fatal(err)
	}
	ifr.SetUint16(unix.IFF_TUN | unix.IFF_NO_PI)
	if err := unix.IoctlIfreq(fd, unix.TUNSETIFF, ifr); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{
		{"addr", "add", tunTestSource + "/24", "dev", tunTestName},
		{"link", "set", tunTestName, "up"},
		{"route", "add", "198.18.0.0/15", "dev", tunTestName},
	} {
		if out, err := exec.Command("ip", args...).CombinedOutput(); err != nil {
			t.Fatalf("ip %v: %v %s", args, err, out)
		}
	}
	return int32(fd)
}

func TestQuicThroughTheTunnel(t *testing.T) {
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
	initial, err := hex.DecodeString(quicInitialOfQuicExample)
	if err != nil {
		t.Fatal(err)
	}
	// What a browser repeats: a packet of the same connection with no name to read in it.
	repeat := make([]byte, len(initial))
	copy(repeat, initial)
	for i := 64; i < len(repeat); i++ {
		repeat[i] ^= 0x5a
	}

	// The site's own server: VLESS with Vision, which ends UDP to port 443 as soon as it gets it.
	own, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer own.Close()
	go func() {
		for {
			conn, err := own.Accept()
			if err != nil {
				return
			}
			go func() { _, _ = io.Copy(io.Discard, conn); _ = conn.Close() }()
		}
	}()
	ownConfig := `{"outbounds": [{"tag": "proxy", "protocol": "vless", "settings": {"vnext": [{"address": "127.0.0.1", "port": ` +
		strconv.Itoa(own.Addr().(*net.TCPAddr).Port) + `, "users": [{"id": "5783a3e7-e373-51cd-8642-c83782b807c5", "encryption": "none", "flow": "xtls-rprx-vision"}]}]},
		  "streamSettings": {"network": "tcp", "security": "none"}}],
		"routing": {"rules": [{"type": "field", "network": "tcp,udp", "outboundTag": "proxy"}]}}`

	cases := []struct {
		name    string
		routing map[string]any
		servers map[string]string
	}{
		{"a site with a server of its own",
			map[string]any{"lanDirect": false, "proxy": []string{"domain:quic.example"}, "proxyServers": map[string]string{"domain:quic.example": "own#1"}},
			map[string]string{"own#1": ownConfig}},
		{"a blocked site", map[string]any{"lanDirect": false, "block": []string{"domain:quic.example"}}, nil},
		// Nothing of the user's about the site: the connected server carries all of it.
		{"a site like any other", map[string]any{"lanDirect": false}, nil},
	}
	port := 41000
	for _, c := range cases {
		for _, held := range []bool{false, true} {
			connected := newUDPSocks(t)
			raw := `{"log": {"loglevel": "none"}, "outbounds": [` + socksOutbound("proxy", connected.port()) + `, {"tag": "direct", "protocol": "freedom"}, {"tag": "block", "protocol": "blackhole"}],
			  "routing": {"rules": [{"type": "field", "network": "tcp,udp", "outboundTag": "proxy"}]}}`
			options, _ := json.Marshal(map[string]any{"logLevel": "none", "routing": c.routing, "routeServers": c.servers})
			built, err := BuildTunnelConfig(raw, string(options))
			if err != nil {
				t.Fatal(err)
			}
			if !held {
				// As the config was before: without the rules that hold QUIC.
				cfg := mustParse(t, built)
				routing := asMap(cfg["routing"])
				var rules []any
				for _, rule := range routing["rules"].([]any) {
					if asMap(rule)["outboundTag"] != quicSinkTag {
						rules = append(rules, rule)
					}
				}
				routing["rules"] = rules
				built = encodeConfig(cfg)
			}
			fd := newTestTun(t)
			if msg := StartTunnel(built, fd); msg != "" {
				t.Fatalf("%s: %s", c.name, msg)
			}
			port++
			browser, err := net.DialUDP("udp4", &net.UDPAddr{IP: net.ParseIP(tunTestSource), Port: port}, &net.UDPAddr{IP: net.ParseIP(tunTestSite), Port: 443})
			if err != nil {
				t.Fatal(err)
			}
			_, _ = browser.Write(initial)
			// A browser repeats after 0.3 s and waits twice as long every next time.
			for _, wait := range []time.Duration{300, 600, 1200} {
				time.Sleep(wait * time.Millisecond)
				_, _ = browser.Write(repeat)
			}
			time.Sleep(500 * time.Millisecond)
			_ = browser.Close()
			_ = Stop()
			_ = exec.Command("ip", "link", "del", tunTestName).Run()

			got := connected.packets()
			t.Logf("%s, QUIC held: %v — the connected server got %d of 4 packets", c.name, held, got)
			switch {
			case c.routing["proxy"] == nil && c.routing["block"] == nil:
				if got != 4 {
					t.Errorf("%s: the connected server got %d packets of 4", c.name, got)
				}
			case c.routing["block"] != nil:
				// No rule of ours is needed: "blackhole" keeps the connection and drops the repeats itself.
				if got != 0 {
					t.Errorf("%s: %d packets got to the connected server past the block", c.name, got)
				}
			case held && got != 0:
				t.Errorf("%s: %d packets got to the connected server past the rule", c.name, got)
			case !held && got != 3:
				// What the rule is for: without it the three repeats go through the connected server.
				t.Errorf("%s: %d packets got to the connected server without the rule, 3 repeats were to", c.name, got)
			}
		}
	}
}
