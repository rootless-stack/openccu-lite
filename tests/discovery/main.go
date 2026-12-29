package main

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/signal"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/hobbyquaker/occulited/internal/eq3disc"
	"github.com/hobbyquaker/occulited/internal/hbrfeth"
	"golang.org/x/net/dns/dnsmessage"
	"golang.org/x/net/ipv4"
)

const (
	defaultMDNSGroup = "224.0.0.251:5353"
	defaultEQ3Group  = "224.0.0.1"
	maxDuration      = 10 * time.Minute
)

// Synthetic test identities only - never real hardware serials or keys.
const (
	simETHSerial   = "SIMETH0001"
	simETHInstance = "HB-RF-ETH-SIMETH0001"
	simETHModType  = "RPI-RF-MOD"
	simETHModSer   = "SIMMOD0001"
	simETHSGTIN    = "3014F711A000000000000001"

	simLGWType    = "eQ3-HM-LGW-App"
	simLGWSerial  = "SIMLGW0001"
	simLGWVersion = "1.1.5"
	simLGWName    = "sim-hm-lgw"

	simHAPType    = "eQ3-HMIP-HAP-App"
	simHAPSerial  = "30150377DC00000000000001"
	simHAPVersion = "2.2.18"
	simHAPName    = "sim-hmip-hap"
)

type serveConfig struct {
	Mode        string
	Fixture     string
	Iface       string
	IP          netip.Addr
	AllowClient netip.Addr
	Duration    time.Duration
	MDNSAddr    string
	HTTPAddr    string
	EQ3Port     int
	OccupiedBy  string
	MaxReplies  int
	Log         *slog.Logger

	// Test hooks for local negative tests.
	DuplicateIdentify bool
	MismatchedCounter bool
	DropFollowUp      bool
}

type responder struct {
	cfg     serveConfig
	replies atomic.Int64

	mdnsPC  net.PacketConn
	httpLn  net.Listener
	httpSrv *http.Server
	eq3PC   net.PacketConn

	wg sync.WaitGroup
}

func (r *responder) allowReply() bool {
	if r.cfg.MaxReplies <= 0 {
		return true
	}
	return r.replies.Add(1) <= int64(r.cfg.MaxReplies)
}

func (r *responder) clientAllowed(addr net.Addr) (netip.Addr, bool) {
	var ip net.IP
	switch a := addr.(type) {
	case *net.UDPAddr:
		ip = a.IP
	case *net.TCPAddr:
		ip = a.IP
	default:
		host, _, err := net.SplitHostPort(addr.String())
		if err != nil {
			return netip.Addr{}, false
		}
		ip = net.ParseIP(host)
	}
	ip4 := ip.To4()
	if ip4 == nil {
		return netip.Addr{}, false
	}
	parsed, ok := netip.AddrFromSlice(ip4)
	if !ok {
		return netip.Addr{}, false
	}
	if r.cfg.AllowClient.IsValid() && parsed != r.cfg.AllowClient {
		return parsed, false
	}
	return parsed, true
}

func startResponder(ctx context.Context, cfg serveConfig) (*responder, error) {
	if !cfg.IP.IsValid() || !cfg.IP.Is4() {
		return nil, fmt.Errorf("ip must be a valid IPv4 address")
	}
	if !cfg.AllowClient.IsValid() || !cfg.AllowClient.Is4() {
		return nil, fmt.Errorf("allow-client must be a valid IPv4 address")
	}
	if cfg.Log == nil {
		cfg.Log = slog.New(slog.NewTextHandler(os.Stdout, nil))
	}
	r := &responder{cfg: cfg}

	var iface *net.Interface
	if cfg.Iface != "" {
		var err error
		iface, err = net.InterfaceByName(cfg.Iface)
		if err != nil {
			return nil, fmt.Errorf("interface %q: %w", cfg.Iface, err)
		}
	}

	wantHBRFETH := cfg.Mode == "hbrfeth" || cfg.Mode == "both"
	wantEQ3 := cfg.Mode == "eq3" || cfg.Mode == "both"
	if !wantHBRFETH && !wantEQ3 {
		return nil, fmt.Errorf("invalid mode %q (want hbrfeth, eq3, or both)", cfg.Mode)
	}

	if wantHBRFETH {
		if err := r.startMDNS(ctx, iface); err != nil {
			r.Close()
			return nil, err
		}
		if err := r.startHTTP(ctx); err != nil {
			r.Close()
			return nil, err
		}
	}
	if wantEQ3 {
		if err := r.startEQ3(ctx, iface); err != nil {
			r.Close()
			return nil, err
		}
	}
	return r, nil
}

func (r *responder) startMDNS(ctx context.Context, iface *net.Interface) error {
	addrStr := r.cfg.MDNSAddr
	if addrStr == "" {
		if iface != nil {
			addrStr = defaultMDNSGroup
		} else {
			addrStr = "127.0.0.1:0"
		}
	}
	udpAddr, err := net.ResolveUDPAddr("udp4", addrStr)
	if err != nil {
		return fmt.Errorf("resolve mdns addr %q: %w", addrStr, err)
	}

	lc := net.ListenConfig{Control: reuseAddrPortControl}
	bindAddr := addrStr
	if udpAddr.IP.IsMulticast() {
		bindAddr = fmt.Sprintf("0.0.0.0:%d", udpAddr.Port)
	}
	pc, err := lc.ListenPacket(ctx, "udp4", bindAddr)
	if err != nil {
		return fmt.Errorf("bind mdns %s: %w", bindAddr, err)
	}
	if udpAddr.IP.IsMulticast() {
		p4 := ipv4.NewPacketConn(pc)
		if err := p4.JoinGroup(iface, &net.UDPAddr{IP: udpAddr.IP}); err != nil {
			_ = pc.Close()
			return fmt.Errorf("join mdns group %s on %v: %w", udpAddr.IP, iface, err)
		}
	}
	r.mdnsPC = pc
	r.cfg.Log.Info("listener started",
		"protocol", "mdns",
		"fixture", "hbrfeth",
		"listen", pc.LocalAddr().String(),
		"group", udpAddr.String(),
		"iface", r.cfg.Iface,
		"allow_client", r.cfg.AllowClient.String(),
	)

	r.wg.Add(1)
	go r.serveMDNS(ctx)
	return nil
}

func (r *responder) serveMDNS(ctx context.Context) {
	defer r.wg.Done()
	buf := make([]byte, 4096)
	for {
		_ = r.mdnsPC.SetReadDeadline(time.Now().Add(500 * time.Millisecond))
		n, from, err := r.mdnsPC.ReadFrom(buf)
		if err != nil {
			var ne net.Error
			if errors.As(err, &ne) && ne.Timeout() {
				if ctx.Err() != nil {
					return
				}
				continue
			}
			return
		}
		srcIP, ok := r.clientAllowed(from)
		if !ok {
			continue
		}
		qID, matched := matchHBRFETHQuery(buf[:n])
		if !matched {
			continue
		}
		if !r.allowReply() {
			r.cfg.Log.Warn("reply budget exhausted", "protocol", "mdns", "client", srcIP.String())
			continue
		}
		resp, err := buildHBRFETHResponse(qID, r.cfg.IP)
		if err != nil {
			continue
		}
		if _, err := r.mdnsPC.WriteTo(resp, from); err != nil {
			r.cfg.Log.Warn("mdns reply failed", "dest", from.String(), "err", err)
			continue
		}
		r.cfg.Log.Info("replied",
			"protocol", "mdns",
			"fixture", "hbrfeth",
			"request", "PTR "+hbrfeth.Service,
			"dest", from.String(),
		)
	}
}

func matchHBRFETHQuery(pkt []byte) (uint16, bool) {
	var p dnsmessage.Parser
	hdr, err := p.Start(pkt)
	if err != nil || hdr.Response {
		return 0, false
	}
	for {
		q, err := p.Question()
		if errors.Is(err, dnsmessage.ErrSectionDone) {
			return 0, false
		}
		if err != nil {
			return 0, false
		}
		if q.Type == dnsmessage.TypePTR && strings.EqualFold(q.Name.String(), hbrfeth.Service) {
			return hdr.ID, true
		}
	}
}

func buildHBRFETHResponse(id uint16, ip netip.Addr) ([]byte, error) {
	b := dnsmessage.NewBuilder(nil, dnsmessage.Header{
		ID:            id,
		Response:      true,
		Authoritative: true,
	})
	if err := b.StartAnswers(); err != nil {
		return nil, err
	}
	if err := b.PTRResource(
		dnsmessage.ResourceHeader{
			Name:  dnsmessage.MustNewName(hbrfeth.Service),
			Type:  dnsmessage.TypePTR,
			Class: dnsmessage.ClassINET,
			TTL:   120,
		},
		dnsmessage.PTRResource{
			PTR: dnsmessage.MustNewName(simETHInstance + "." + hbrfeth.Service),
		},
	); err != nil {
		return nil, err
	}
	if err := b.StartAdditionals(); err != nil {
		return nil, err
	}
	if err := b.AResource(
		dnsmessage.ResourceHeader{
			Name:  dnsmessage.MustNewName(simETHInstance + ".local."),
			Type:  dnsmessage.TypeA,
			Class: dnsmessage.ClassINET,
			TTL:   120,
		},
		dnsmessage.AResource{A: ip.As4()},
	); err != nil {
		return nil, err
	}
	return b.Finish()
}

func (r *responder) startHTTP(ctx context.Context) error {
	addrStr := r.cfg.HTTPAddr
	if addrStr == "" {
		addrStr = "127.0.0.1:0"
	}
	ln, err := net.Listen("tcp4", addrStr)
	if err != nil {
		return fmt.Errorf("bind http %s: %w", addrStr, err)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/", r.handleHTTP)
	srv := &http.Server{
		Handler:           mux,
		ReadHeaderTimeout: 3 * time.Second,
	}
	r.httpLn = ln
	r.httpSrv = srv
	r.cfg.Log.Info("listener started",
		"protocol", "http",
		"fixture", "hbrfeth",
		"listen", ln.Addr().String(),
		"allow_client", r.cfg.AllowClient.String(),
	)

	r.wg.Add(1)
	go func() {
		defer r.wg.Done()
		_ = srv.Serve(ln)
	}()
	go func() {
		<-ctx.Done()
		shutCtx, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		_ = srv.Shutdown(shutCtx)
	}()
	return nil
}

func (r *responder) handleHTTP(w http.ResponseWriter, req *http.Request) {
	host, _, err := net.SplitHostPort(req.RemoteAddr)
	if err != nil {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	srcIP, err := netip.ParseAddr(host)
	if err != nil || (r.cfg.AllowClient.IsValid() && srcIP != r.cfg.AllowClient) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	if req.URL.Path != "/sysinfo.json" {
		http.NotFound(w, req)
		return
	}
	if req.Method != http.MethodGet {
		w.Header().Set("Allow", http.MethodGet)
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	if !r.allowReply() {
		http.Error(w, "rate limited", http.StatusTooManyRequests)
		return
	}
	remoteAddr := r.cfg.OccupiedBy
	if remoteAddr == "" {
		remoteAddr = "0.0.0.0"
	}
	payload := map[string]any{
		"sysInfo": map[string]string{
			"serial":                    simETHSerial,
			"currentVersion":            "1.3.0-sim",
			"rawUartRemoteAddress":      remoteAddr,
			"radioModuleType":           simETHModType,
			"radioModuleSerial":         simETHModSer,
			"radioModuleBidCosRadioMAC": "0x112233",
			"radioModuleHmIPRadioMAC":   "0x445566",
			"radioModuleSGTIN":          simETHSGTIN,
		},
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(payload)
	r.cfg.Log.Info("replied",
		"protocol", "http",
		"fixture", "hbrfeth",
		"request", "GET /sysinfo.json",
		"dest", req.RemoteAddr,
	)
}

func (r *responder) startEQ3(ctx context.Context, iface *net.Interface) error {
	bindAddr := fmt.Sprintf("127.0.0.1:%d", r.cfg.EQ3Port)
	if iface != nil {
		bindAddr = fmt.Sprintf("0.0.0.0:%d", r.cfg.EQ3Port)
	}
	lc := net.ListenConfig{Control: reuseAddrPortControl}
	pc, err := lc.ListenPacket(ctx, "udp4", bindAddr)
	if err != nil {
		return fmt.Errorf("bind eq3 %s: %w", bindAddr, err)
	}
	if iface != nil {
		p4 := ipv4.NewPacketConn(pc)
		if err := p4.JoinGroup(iface, &net.UDPAddr{IP: net.ParseIP(defaultEQ3Group)}); err != nil {
			_ = pc.Close()
			return fmt.Errorf("join eq3 group %s on %s: %w", defaultEQ3Group, iface.Name, err)
		}
	}
	r.eq3PC = pc
	r.cfg.Log.Info("listener started",
		"protocol", "eq3",
		"fixture", r.cfg.Fixture,
		"listen", pc.LocalAddr().String(),
		"iface", r.cfg.Iface,
		"allow_client", r.cfg.AllowClient.String(),
	)

	r.wg.Add(1)
	go r.serveEQ3(ctx)
	return nil
}

type eq3Fixture struct {
	name     string
	version  byte
	typ      string
	serial   string
	fwVer    string
	services []eq3disc.Service
	devName  string
}

func (r *responder) eq3Fixtures() []eq3Fixture {
	lgw := eq3Fixture{
		name:     "lgw",
		version:  2,
		typ:      simLGWType,
		serial:   simLGWSerial,
		fwVer:    simLGWVersion,
		services: []eq3disc.Service{{Protocol: 2, Port: 2000}, {Protocol: 42, Port: 2001}},
		devName:  simLGWName,
	}
	hap := eq3Fixture{
		name:    "hap",
		version: 4,
		typ:     simHAPType,
		serial:  simHAPSerial,
		fwVer:   simHAPVersion,
		devName: simHAPName,
	}
	switch r.cfg.Fixture {
	case "lgw":
		return []eq3Fixture{lgw}
	case "hap":
		return []eq3Fixture{hap}
	default:
		return []eq3Fixture{lgw, hap}
	}
}

func (r *responder) serveEQ3(ctx context.Context) {
	defer r.wg.Done()
	buf := make([]byte, 2048)
	for {
		_ = r.eq3PC.SetReadDeadline(time.Now().Add(500 * time.Millisecond))
		n, from, err := r.eq3PC.ReadFrom(buf)
		if err != nil {
			var ne net.Error
			if errors.As(err, &ne) && ne.Timeout() {
				if ctx.Err() != nil {
					return
				}
				continue
			}
			return
		}
		if _, ok := r.clientAllowed(from); !ok {
			continue
		}
		req, ok := eq3disc.ParseRequest(buf[:n])
		if !ok {
			continue
		}
		for _, fx := range r.eq3Fixtures() {
			if !eq3disc.IsTarget(req.Type, fx.typ) || !eq3disc.IsTarget(req.Serial, fx.serial) {
				continue
			}
			r.replyEQ3(from, req, fx)
		}
	}
}

func (r *responder) replyEQ3(from net.Addr, req eq3disc.Request, fx eq3Fixture) {
	counter := req.Counter
	if r.cfg.MismatchedCounter && req.Opcode == eq3disc.OpIdentify {
		counter = req.Counter + 1
	}

	var code byte = eq3disc.CodeOK
	var data []byte

	switch req.Opcode {
	case eq3disc.OpIdentify:
		data = buildIdentifyData(fx)
	case eq3disc.OpCurrent:
		if r.cfg.DropFollowUp {
			return
		}
		data = buildAddresses(r.cfg.IP)
	case eq3disc.OpConfig:
		if r.cfg.DropFollowUp {
			return
		}
		data = buildConfigData(r.cfg.IP, fx.devName)
	default:
		// Read-only responder: reject writes ('C') and any other opcodes.
		code = eq3disc.CodeError
	}

	raw := encodeEQ3Answer(fx.version, req.Sender, counter, fx.typ, fx.serial, req.Opcode, code, data)
	sendCount := 1
	if r.cfg.DuplicateIdentify && req.Opcode == eq3disc.OpIdentify {
		sendCount = 2
	}
	for i := 0; i < sendCount; i++ {
		if !r.allowReply() {
			r.cfg.Log.Warn("reply budget exhausted", "protocol", "eq3", "fixture", fx.name)
			return
		}
		if _, err := r.eq3PC.WriteTo(raw, from); err != nil {
			r.cfg.Log.Warn("eq3 reply failed", "fixture", fx.name, "dest", from.String(), "err", err)
			return
		}
	}
	r.cfg.Log.Info("replied",
		"protocol", "eq3",
		"fixture", fx.name,
		"request", fmt.Sprintf("op=%q code=0x%02x", req.Opcode, code),
		"dest", from.String(),
	)
}

func encodeEQ3Answer(ver byte, sender [3]byte, counter byte, typ, serial string, op, code byte, data []byte) []byte {
	b := make([]byte, 0, 10+len(typ)+len(serial)+len(data))
	b = append(b, ver)
	b = append(b, sender[:]...)
	b = append(b, counter)
	b = append(b, typ...)
	b = append(b, 0)
	b = append(b, serial...)
	b = append(b, 0, '>', op, code)
	return append(b, data...)
}

func buildIdentifyData(fx eq3Fixture) []byte {
	var b []byte
	b = append(b, fx.fwVer...)
	b = append(b, 0)
	for _, s := range fx.services {
		var pair [4]byte
		binary.BigEndian.PutUint16(pair[0:2], uint16(s.Protocol))
		binary.BigEndian.PutUint16(pair[2:4], uint16(s.Port))
		b = append(b, pair[:]...)
	}
	b = append(b, 0, 0)
	return b
}

func buildAddresses(ip netip.Addr) []byte {
	a := ip.As4()
	gw := [4]byte{a[0], a[1], a[2], 1}
	mask := [4]byte{255, 255, 255, 0}
	dns2 := [4]byte{0, 0, 0, 0}
	out := make([]byte, 20)
	copy(out[0:4], a[:])
	copy(out[4:8], gw[:])
	copy(out[8:12], mask[:])
	copy(out[12:16], gw[:])
	copy(out[16:20], dns2[:])
	return out
}

func buildConfigData(ip netip.Addr, name string) []byte {
	out := buildAddresses(ip)
	out = append(out, eq3disc.FlagDHCP|eq3disc.FlagAutoIP, eq3disc.CryptOn, 16)
	out = append(out, name...)
	out = append(out, 0)
	return out
}

func (r *responder) Close() {
	if r.mdnsPC != nil {
		_ = r.mdnsPC.Close()
	}
	if r.httpSrv != nil {
		_ = r.httpSrv.Close()
	}
	if r.httpLn != nil {
		_ = r.httpLn.Close()
	}
	if r.eq3PC != nil {
		_ = r.eq3PC.Close()
	}
	r.wg.Wait()
}

func runServe(args []string) int {
	fs := flag.NewFlagSet("serve", flag.ContinueOnError)
	mode := fs.String("mode", "both", "protocols to serve: hbrfeth, eq3, or both")
	fixture := fs.String("fixture", "both", "eQ-3 fixtures: lgw, hap, or both")
	iface := fs.String("iface", "", "network interface for LAN multicast join (empty = loopback)")
	ipStr := fs.String("ip", "127.0.0.1", "responder IPv4 address")
	allowStr := fs.String("allow-client", "", "permitted client IPv4 address (required in LAN mode)")
	duration := fs.Duration("duration", 60*time.Second, "maximum run duration (0 = no timeout, otherwise capped at 10m)")
	mdnsAddr := fs.String("mdns-addr", "", "mDNS listen address (default 224.0.0.251:5353 in LAN mode)")
	httpAddr := fs.String("http-addr", "", "HTTP listen address for /sysinfo.json (default <ip>:18080 in LAN mode)")
	eq3Port := fs.Int("eq3-port", eq3disc.Port, "eQ-3 UDP port")
	occupiedBy := fs.String("occupied-by", "0.0.0.0", "rawUartRemoteAddress in /sysinfo.json")
	maxReplies := fs.Int("max-replies", 200, "maximum total replies before rate-limiting (0 = unlimited)")
	if err := fs.Parse(args); err != nil {
		return 2
	}

	if *duration < 0 || *duration > maxDuration {
		fmt.Fprintf(os.Stderr, "duration must be 0 (no timeout) or between 1s and %s\n", maxDuration)
		return 2
	}
	ip, err := netip.ParseAddr(*ipStr)
	if err != nil || !ip.Is4() {
		fmt.Fprintf(os.Stderr, "invalid --ip %q\n", *ipStr)
		return 2
	}
	if *allowStr == "" {
		if *iface != "" {
			fmt.Fprintln(os.Stderr, "--allow-client is required when --iface is set")
			return 2
		}
		*allowStr = "127.0.0.1"
	}
	allowIP, err := netip.ParseAddr(*allowStr)
	if err != nil || !allowIP.Is4() {
		fmt.Fprintf(os.Stderr, "invalid --allow-client %q\n", *allowStr)
		return 2
	}
	if *iface != "" && *httpAddr == "" {
		*httpAddr = fmt.Sprintf("%s:18080", ip.String())
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if *duration > 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, *duration)
		defer cancel()
	}

	cfg := serveConfig{
		Mode:        *mode,
		Fixture:     *fixture,
		Iface:       *iface,
		IP:          ip,
		AllowClient: allowIP,
		Duration:    *duration,
		MDNSAddr:    *mdnsAddr,
		HTTPAddr:    *httpAddr,
		EQ3Port:     *eq3Port,
		OccupiedBy:  *occupiedBy,
		MaxReplies:  *maxReplies,
		Log:         slog.New(slog.NewTextHandler(os.Stdout, nil)),
	}
	r, err := startResponder(ctx, cfg)
	if err != nil {
		fmt.Fprintf(os.Stderr, "start failed: %v\n", err)
		return 1
	}
	defer r.Close()

	<-ctx.Done()
	cfg.Log.Info("stopping", "reason", ctx.Err())
	return 0
}

type probeOutput struct {
	Mode       string          `json:"mode"`
	HBRFETH    []hbrfeth.Board `json:"hbrfeth,omitempty"`
	HBRFETHErr string          `json:"hbrfeth_error,omitempty"`
	DirectInfo *hbrfeth.Board  `json:"direct_info,omitempty"`
	DirectErr  string          `json:"direct_info_error,omitempty"`
	EQ3        []eq3disc.Found `json:"eq3,omitempty"`
	EQ3Err     string          `json:"eq3_error,omitempty"`
	ElapsedMs  int64           `json:"elapsed_ms"`
}

func runProbe(args []string) int {
	fs := flag.NewFlagSet("probe", flag.ContinueOnError)
	mode := fs.String("mode", "both", "protocols to probe: hbrfeth, eq3, or both")
	mdnsAddr := fs.String("mdns-addr", defaultMDNSGroup, "mDNS destination address")
	httpPort := fs.Int("http-port", 0, "override HTTP port for /sysinfo.json (0 = default port 80)")
	eq3Port := fs.Int("eq3-port", eq3disc.Port, "eQ-3 UDP port")
	timeout := fs.Duration("timeout", 2500*time.Millisecond, "per-protocol scan wait")
	infoAddr := fs.String("info-addr", "", "optional direct /sysinfo.json IPv4 check")
	if err := fs.Parse(args); err != nil {
		return 2
	}

	start := time.Now()
	out := probeOutput{Mode: *mode}

	wantHBRFETH := *mode == "hbrfeth" || *mode == "both"
	wantEQ3 := *mode == "eq3" || *mode == "both"

	if wantHBRFETH {
		hc := &hbrfeth.Client{
			MDNSAddr: *mdnsAddr,
		}
		if *httpPort > 0 {
			port := *httpPort
			hc.BaseURL = func(addr string) string {
				return fmt.Sprintf("http://%s:%d", addr, port)
			}
		}
		ctx, cancel := context.WithTimeout(context.Background(), *timeout+3*time.Second)
		boards, err := hc.Find(ctx, *timeout, "", nil)
		cancel()
		if err != nil {
			out.HBRFETHErr = err.Error()
		} else {
			out.HBRFETH = boards
		}
		if *infoAddr != "" {
			ctx2, cancel2 := context.WithTimeout(context.Background(), 3*time.Second)
			b, err := hc.Info(ctx2, *infoAddr)
			cancel2()
			if err != nil {
				out.DirectErr = err.Error()
			} else {
				out.DirectInfo = &b
			}
		}
	}

	if wantEQ3 {
		ec := &eq3disc.Client{
			Port:    *eq3Port,
			Wait:    *timeout,
			Timeout: time.Second,
		}
		ctx, cancel := context.WithTimeout(context.Background(), *timeout+4*time.Second)
		found, err := ec.Scan(ctx)
		cancel()
		if err != nil {
			out.EQ3Err = err.Error()
		} else {
			out.EQ3 = found
		}
	}

	out.ElapsedMs = time.Since(start).Milliseconds()
	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	_ = enc.Encode(out)
	return 0
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: discovery-sim <serve|probe> [flags]")
		os.Exit(2)
	}
	switch os.Args[1] {
	case "serve":
		os.Exit(runServe(os.Args[2:]))
	case "probe":
		os.Exit(runProbe(os.Args[2:]))
	default:
		fmt.Fprintf(os.Stderr, "unknown subcommand %q (want serve or probe)\n", os.Args[1])
		os.Exit(2)
	}
}
