// localhost-proxy routes http://<name>.localhost and http://*.<name>.localhost
// to 127.0.0.1:<port> (usually an SSH LocalForward), so that several remote
// machines can be opened without a port number. pf redirects port 80 to this
// proxy (see install.sh); the proxy itself runs without root.
package main

import (
	"errors"
	"flag"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// routes maps "<name>.localhost" to its upstream.
type routes map[string]*url.URL

// String and Set implement flag.Value for repeated -route <name>=<port> flags.
func (rs routes) String() string { return fmt.Sprint(map[string]*url.URL(rs)) }

func (rs routes) Set(s string) error {
	name, port, ok := strings.Cut(s, "=")
	if !ok || name == "" || strings.Contains(name, ".") {
		return fmt.Errorf("want <name>=<port>, got %q", s)
	}
	if n, err := strconv.Atoi(port); err != nil || n < 1 || n > 65535 {
		return fmt.Errorf("invalid port %q", port)
	}
	rs[strings.ToLower(name)+".localhost"] = &url.URL{Scheme: "http", Host: net.JoinHostPort("127.0.0.1", port)}
	return nil
}

func main() {
	rs := routes{}
	flag.Var(rs, "route", "<name>=<port>: proxy <name>.localhost and *.<name>.localhost to 127.0.0.1:<port> (repeatable)")
	port := flag.String("port", "8780", "port to listen on, on 127.0.0.1 and ::1")
	flag.Parse()
	if len(rs) == 0 {
		log.Fatal("no -route given")
	}

	h := newHandler(rs)
	errc := make(chan error)
	for _, ip := range []string{"127.0.0.1", "::1"} {
		srv := &http.Server{
			Addr:              net.JoinHostPort(ip, *port),
			Handler:           h,
			ReadHeaderTimeout: 10 * time.Second,
			IdleTimeout:       2 * time.Minute,
		}
		go func() { errc <- srv.ListenAndServe() }()
	}
	log.Fatal(<-errc)
}

// newHandler returns a handler that picks the upstream by the longest
// "<name>.localhost" suffix of the Host header. Unknown hosts get 421, so that
// a page on another site cannot reach the upstreams through DNS rebinding.
func newHandler(rs routes) http.Handler {
	proxies := make(map[string]http.Handler, len(rs))
	for host, target := range rs {
		proxies[host] = newProxy(target)
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		for host := hostname(r.Host); host != ""; {
			if p, ok := proxies[host]; ok {
				p.ServeHTTP(w, r)
				return
			}
			_, host, _ = strings.Cut(host, ".")
		}
		http.Error(w, "unknown host", http.StatusMisdirectedRequest)
	})
}

// hostname strips the port and the trailing dot, and lowercases the host.
func hostname(host string) string {
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	return strings.TrimSuffix(strings.ToLower(host), ".")
}

// newProxy returns a handler that forwards to target as is, including
// WebSocket and SSE. The Host header is kept, because the remote side routes
// and checks the origin by it.
func newProxy(target *url.URL) http.Handler {
	return &httputil.ReverseProxy{
		Rewrite: func(pr *httputil.ProxyRequest) {
			pr.SetURL(target)
			pr.Out.Host = pr.In.Host
		},
		FlushInterval: -1,
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			log.Printf("proxy %s: %v", r.Host, err)
			msg := "cannot connect to " + target.Host
			if errors.Is(err, syscall.ECONNREFUSED) {
				msg += " (is the SSH forwarding running?)"
			}
			http.Error(w, msg, http.StatusBadGateway)
		},
	}
}
