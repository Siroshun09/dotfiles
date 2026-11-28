package main

import (
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

// startUpstream starts a server that replies with its name and the Host it received.
func startUpstream(t *testing.T, name string) string {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, name+" host="+r.Host+" path="+r.URL.Path)
	}))
	t.Cleanup(srv.Close)
	u, _ := url.Parse(srv.URL)
	return u.Port()
}

func TestRouting(t *testing.T) {
	rs := routes{}
	for _, r := range []string{"agent-box=" + startUpstream(t, "agent-box"), "other=" + startUpstream(t, "other"), "dead=1"} {
		if err := rs.Set(r); err != nil {
			t.Fatal(err)
		}
	}
	proxy := httptest.NewServer(newHandler(rs))
	t.Cleanup(proxy.Close)

	tests := []struct {
		host     string
		wantCode int
		wantBody string
	}{
		{"agent-box.localhost", 200, "agent-box host=agent-box.localhost path=/x"},
		{"term.agent-box.localhost", 200, "agent-box host=term.agent-box.localhost path=/x"},
		{"Term.Agent-Box.localhost.:80", 200, "agent-box host=Term.Agent-Box.localhost.:80 path=/x"},
		{"a.b.other.localhost", 200, "other host=a.b.other.localhost path=/x"},
		{"dead.localhost", 502, "is the SSH forwarding running?"},
		{"localhost", 421, ""},
		{"unknown.localhost", 421, ""},
		{"agent-box.localhost.evil.example", 421, ""},
		{"agent-box-localhost", 421, ""},
		{"127.0.0.1", 421, ""},
	}
	for _, tt := range tests {
		t.Run(tt.host, func(t *testing.T) {
			req, _ := http.NewRequest("GET", proxy.URL+"/x", nil)
			req.Host = tt.host
			res, err := http.DefaultClient.Do(req)
			if err != nil {
				t.Fatal(err)
			}
			defer res.Body.Close()
			body, _ := io.ReadAll(res.Body)
			if res.StatusCode != tt.wantCode || !strings.Contains(string(body), tt.wantBody) {
				t.Errorf("got %d %q, want %d %q", res.StatusCode, body, tt.wantCode, tt.wantBody)
			}
		})
	}
}

func TestRouteFlag(t *testing.T) {
	for _, s := range []string{"agent-box", "=8700", "a.b=8700", "x=0", "x=65536", "x=port"} {
		if err := (routes{}).Set(s); err == nil {
			t.Errorf("Set(%q) succeeded, want error", s)
		}
	}
}
