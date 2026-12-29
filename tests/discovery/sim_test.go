package main

import (
	"context"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"testing"
	"time"

	"github.com/hobbyquaker/occulited/internal/eq3disc"
	"github.com/hobbyquaker/occulited/internal/hbrfeth"
	"golang.org/x/net/dns/dnsmessage"
)

func quietLogger() *slog.Logger {
	return slog.New(slog.NewTextHandler(io.Discard, nil))
}

func TestHBRFETHFreeAndOccupied(t *testing.T) {
	for _, tc := range []struct {
		name       string
		occupiedBy string
		own        []string
		wantState  string
	}{
		{name: "free", occupiedBy: "0.0.0.0", own: []string{"127.0.0.1"}, wantState: "free"},
		{name: "occupied_other", occupiedBy: "192.0.2.99", own: []string{"127.0.0.1"}, wantState: "other"},
		{name: "occupied_self", occupiedBy: "127.0.0.1", own: []string{"127.0.0.1"}, wantState: "this"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()

			r, err := startResponder(ctx, serveConfig{
				Mode:        "hbrfeth",
				IP:          netip.MustParseAddr("127.0.0.1"),
				AllowClient: netip.MustParseAddr("127.0.0.1"),
				MDNSAddr:    "127.0.0.1:0",
				HTTPAddr:    "127.0.0.1:0",
				OccupiedBy:  tc.occupiedBy,
				MaxReplies:  20,
				Log:         quietLogger(),
			})
			if err != nil {
				t.Fatalf("startResponder: %v", err)
			}
			defer r.Close()

			httpURL := "http://" + r.httpLn.Addr().String()
			c := &hbrfeth.Client{
				MDNSAddr: r.mdnsPC.LocalAddr().String(),
				BaseURL:  func(string) string { return httpURL },
			}
			boards, err := c.Find(ctx, 400*time.Millisecond, "", tc.own)
			if err != nil {
				t.Fatalf("Find: %v", err)
			}
			if len(boards) != 1 {
				t.Fatalf("got %d boards, want 1", len(boards))
			}
			b := boards[0]
			if b.Address != "127.0.0.1" || b.Serial != simETHSerial || b.ModuleType != simETHModType || b.ModuleSGTIN != simETHSGTIN {
				t.Fatalf("unexpected board: %+v", b)
			}
			if b.State != tc.wantState {
				t.Fatalf("State = %q, want %q", b.State, tc.wantState)
			}
		})
	}
}

func TestHBRFETHNegative(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	r, err := startResponder(ctx, serveConfig{
		Mode:        "hbrfeth",
		IP:          netip.MustParseAddr("127.0.0.1"),
		AllowClient: netip.MustParseAddr("127.0.0.1"),
		MDNSAddr:    "127.0.0.1:0",
		HTTPAddr:    "127.0.0.1:0",
		MaxReplies:  20,
		Log:         quietLogger(),
	})
	if err != nil {
		t.Fatalf("startResponder: %v", err)
	}
	defer r.Close()

	// Unrelated mDNS question must be ignored.
	pc, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer pc.Close()

	b := dnsmessage.NewBuilder(nil, dnsmessage.Header{ID: 42})
	_ = b.StartQuestions()
	_ = b.Question(dnsmessage.Question{
		Name:  dnsmessage.MustNewName("_http._tcp.local."),
		Type:  dnsmessage.TypePTR,
		Class: dnsmessage.ClassINET,
	})
	q, err := b.Finish()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := pc.WriteTo(q, r.mdnsPC.LocalAddr()); err != nil {
		t.Fatal(err)
	}
	_ = pc.SetReadDeadline(time.Now().Add(150 * time.Millisecond))
	buf := make([]byte, 512)
	if n, _, err := pc.ReadFrom(buf); err == nil {
		t.Fatalf("expected no reply for unrelated mDNS question, got %d bytes", n)
	}

	// Non-GET HTTP method must return 405; unknown path must return 404.
	httpBase := "http://" + r.httpLn.Addr().String()
	resp, err := http.Post(httpBase+"/sysinfo.json", "application/json", strings.NewReader("{}"))
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("POST /sysinfo.json status = %d, want 405", resp.StatusCode)
	}
	resp2, err := http.Get(httpBase + "/other")
	if err != nil {
		t.Fatal(err)
	}
	_ = resp2.Body.Close()
	if resp2.StatusCode != http.StatusNotFound {
		t.Fatalf("GET /other status = %d, want 404", resp2.StatusCode)
	}
}

func TestHBRFETHDisallowedClientIgnored(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	r, err := startResponder(ctx, serveConfig{
		Mode:        "hbrfeth",
		IP:          netip.MustParseAddr("127.0.0.1"),
		AllowClient: netip.MustParseAddr("192.0.2.50"), // does not match 127.0.0.1
		MDNSAddr:    "127.0.0.1:0",
		HTTPAddr:    "127.0.0.1:0",
		MaxReplies:  20,
		Log:         quietLogger(),
	})
	if err != nil {
		t.Fatalf("startResponder: %v", err)
	}
	defer r.Close()

	c := &hbrfeth.Client{
		MDNSAddr: r.mdnsPC.LocalAddr().String(),
		BaseURL:  func(string) string { return "http://" + r.httpLn.Addr().String() },
	}
	boards, err := c.Find(ctx, 200*time.Millisecond, "", nil)
	if err != nil {
		t.Fatalf("Find: %v", err)
	}
	if len(boards) != 0 {
		t.Fatalf("expected 0 boards for disallowed client, got %+v", boards)
	}
}

func loopbackEQ3Client(port int) *eq3disc.Client {
	return &eq3disc.Client{
		Port:    port,
		Wait:    250 * time.Millisecond,
		Timeout: 200 * time.Millisecond,
		Targets: func() []netip.Addr { return []netip.Addr{netip.MustParseAddr("127.0.0.1")} },
		Own:     func() map[netip.Addr]bool { return nil },
	}
}

func TestEQ3BothFixturesAndReadOnlyWrite(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	r, err := startResponder(ctx, serveConfig{
		Mode:        "eq3",
		Fixture:     "both",
		IP:          netip.MustParseAddr("127.0.0.1"),
		AllowClient: netip.MustParseAddr("127.0.0.1"),
		EQ3Port:     0,
		MaxReplies:  50,
		Log:         quietLogger(),
	})
	if err != nil {
		t.Fatalf("startResponder: %v", err)
	}
	defer r.Close()

	c := loopbackEQ3Client(r.eq3PC.LocalAddr().(*net.UDPAddr).Port)
	found, err := c.Scan(ctx)
	if err != nil {
		t.Fatalf("Scan: %v", err)
	}
	if len(found) != 2 {
		t.Fatalf("got %d devices, want 2: %+v", len(found), found)
	}

	bySerial := map[string]eq3disc.Found{}
	for _, d := range found {
		bySerial[d.Serial] = d
	}

	lgw, ok := bySerial[simLGWSerial]
	if !ok {
		t.Fatalf("missing HM-LGW fixture %s", simLGWSerial)
	}
	if lgw.Type != simLGWType || lgw.Version != simLGWVersion || lgw.ProtocolVersion != 2 || len(lgw.Services) != 2 {
		t.Fatalf("unexpected HM-LGW: %+v", lgw)
	}
	if lgw.Runtime == nil || lgw.Config == nil || lgw.Config.Name != simLGWName || !lgw.Config.DHCP || lgw.Config.Crypt&eq3disc.CryptOn == 0 {
		t.Fatalf("unexpected HM-LGW runtime/config: %+v %+v", lgw.Runtime, lgw.Config)
	}

	hap, ok := bySerial[simHAPSerial]
	if !ok {
		t.Fatalf("missing HmIP-HAP fixture %s", simHAPSerial)
	}
	if hap.Type != simHAPType || hap.Version != simHAPVersion || hap.ProtocolVersion != 4 || len(hap.Services) != 0 {
		t.Fatalf("unexpected HmIP-HAP: %+v", hap)
	}
	if hap.Runtime == nil || hap.Config == nil || hap.Config.Name != simHAPName {
		t.Fatalf("unexpected HmIP-HAP runtime/config: %+v %+v", hap.Runtime, hap.Config)
	}

	// Read-only responder must reject OpWrite ('C') with NAK -> Configure returns error.
	if _, err := c.Configure(ctx, netip.MustParseAddr("127.0.0.1"), simLGWType, simLGWSerial, *lgw.Config, "test-pass"); err == nil {
		t.Fatalf("Configure succeeded on read-only responder, want error")
	}
}

func TestEQ3NegativeCases(t *testing.T) {
	t.Run("duplicate_reply_deduplicated", func(t *testing.T) {
		ctx, cancel := context.WithCancel(context.Background())
		defer cancel()
		r, err := startResponder(ctx, serveConfig{
			Mode:              "eq3",
			Fixture:           "lgw",
			IP:                netip.MustParseAddr("127.0.0.1"),
			AllowClient:       netip.MustParseAddr("127.0.0.1"),
			EQ3Port:           0,
			DuplicateIdentify: true,
			MaxReplies:        20,
			Log:               quietLogger(),
		})
		if err != nil {
			t.Fatal(err)
		}
		defer r.Close()

		c := loopbackEQ3Client(r.eq3PC.LocalAddr().(*net.UDPAddr).Port)
		found, err := c.Scan(ctx)
		if err != nil {
			t.Fatal(err)
		}
		if len(found) != 1 {
			t.Fatalf("got %d devices after duplicate identify, want 1", len(found))
		}
	})

	t.Run("mismatched_counter_ignored", func(t *testing.T) {
		ctx, cancel := context.WithCancel(context.Background())
		defer cancel()
		r, err := startResponder(ctx, serveConfig{
			Mode:              "eq3",
			Fixture:           "lgw",
			IP:                netip.MustParseAddr("127.0.0.1"),
			AllowClient:       netip.MustParseAddr("127.0.0.1"),
			EQ3Port:           0,
			MismatchedCounter: true,
			MaxReplies:        20,
			Log:               quietLogger(),
		})
		if err != nil {
			t.Fatal(err)
		}
		defer r.Close()

		c := loopbackEQ3Client(r.eq3PC.LocalAddr().(*net.UDPAddr).Port)
		found, err := c.Scan(ctx)
		if err != nil {
			t.Fatal(err)
		}
		if len(found) != 0 {
			t.Fatalf("got %d devices with mismatched counter, want 0", len(found))
		}
	})

	t.Run("missing_followup_partial_result", func(t *testing.T) {
		ctx, cancel := context.WithCancel(context.Background())
		defer cancel()
		r, err := startResponder(ctx, serveConfig{
			Mode:         "eq3",
			Fixture:      "hap",
			IP:           netip.MustParseAddr("127.0.0.1"),
			AllowClient:  netip.MustParseAddr("127.0.0.1"),
			EQ3Port:      0,
			DropFollowUp: true,
			MaxReplies:   20,
			Log:          quietLogger(),
		})
		if err != nil {
			t.Fatal(err)
		}
		defer r.Close()

		c := loopbackEQ3Client(r.eq3PC.LocalAddr().(*net.UDPAddr).Port)
		found, err := c.Scan(ctx)
		if err != nil {
			t.Fatal(err)
		}
		if len(found) != 1 {
			t.Fatalf("got %d devices with dropped follow-up, want 1", len(found))
		}
		if found[0].Runtime != nil || found[0].Config != nil {
			t.Fatalf("expected nil Runtime/Config when follow-up dropped, got %+v", found[0])
		}
	})

	t.Run("disallowed_client_ignored", func(t *testing.T) {
		ctx, cancel := context.WithCancel(context.Background())
		defer cancel()
		r, err := startResponder(ctx, serveConfig{
			Mode:        "eq3",
			Fixture:     "both",
			IP:          netip.MustParseAddr("127.0.0.1"),
			AllowClient: netip.MustParseAddr("192.0.2.50"),
			EQ3Port:     0,
			MaxReplies:  20,
			Log:         quietLogger(),
		})
		if err != nil {
			t.Fatal(err)
		}
		defer r.Close()

		c := loopbackEQ3Client(r.eq3PC.LocalAddr().(*net.UDPAddr).Port)
		found, err := c.Scan(ctx)
		if err != nil {
			t.Fatal(err)
		}
		if len(found) != 0 {
			t.Fatalf("expected 0 devices for disallowed client, got %+v", found)
		}
	})
}
