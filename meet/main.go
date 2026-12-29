package main

import (
	"context"
	"errors"
	"flag"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

// counters are all the server ever says about its use.
type counters struct {
	invites, notes atomic.Int64
	mu             sync.Mutex
	codes          map[int]int64
}

func (c *counters) refused(status int) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.codes == nil {
		c.codes = map[int]int64{}
	}
	c.codes[status]++
}

func (s *server) report(log *slog.Logger) {
	s.mu.Lock()
	phones, invites := len(s.phones), len(s.invites)
	s.mu.Unlock()
	s.count.mu.Lock()
	refused := s.count.codes
	s.count.codes = nil
	s.count.mu.Unlock()
	log.Info("minute", "phones", phones, "open", invites, "invites", s.count.invites.Swap(0),
		"notes", s.count.notes.Swap(0), "refused", refused)
}

var installed = regexp.MustCompile(`^/a/[A-Za-z0-9_-]{8,32}/$`)

// page serves the built page for someone who hosts it all themselves, with the
// headers and addresses that _headers and _redirects in web/dist give a static host.
func page(dir string, api http.Handler) http.Handler {
	files := http.FileServer(http.Dir(dir))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, "/v1/") {
			api.ServeHTTP(w, r)
			return
		}
		h := w.Header()
		h.Set("Content-Security-Policy", pagePolicy("'self'"))
		h.Set("X-Frame-Options", "DENY")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Cache-Control", "no-cache")
		switch p := r.URL.Path; {
		case p == "/":
			http.Redirect(w, r, "/home/", http.StatusFound)
			return
		case installed.MatchString(p):
			r.URL.Path = "/home/" // an installed app: the page finds out which
		case p == "/p":
			r.URL.Path = "/p/"
		}
		files.ServeHTTP(w, r)
	})
}

func pagePolicy(meet string) string {
	return "default-src 'none'; script-src 'self'; worker-src 'self'; style-src 'self'; " +
		"img-src 'self' blob: data:; media-src blob:; manifest-src 'self' blob:; connect-src " + meet + "; " +
		"base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
}

func httpServer(listen string, handler http.Handler) *http.Server {
	return &http.Server{
		Addr: listen, Handler: handler,
		ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 15 * time.Second, IdleTimeout: 2 * time.Minute,
		MaxHeaderBytes: 8 << 10,
		// net/http's own lines name client addresses.
		ErrorLog: slog.NewLogLogger(slog.DiscardHandler, slog.LevelError),
	}
}

func main() {
	listen := flag.String("listen", "127.0.0.1:8080", "address to serve on")
	cert := flag.String("cert", "", "TLS certificate file; without one, put a TLS proxy in front")
	key := flag.String("key", "", "TLS key file")
	proxy := flag.String("proxy-header", "", "header in which a trusted proxy names the client, such as X-Forwarded-For")
	site := flag.String("site", "", "also serve the built page from this folder")
	flag.Parse()

	log := slog.New(slog.NewJSONHandler(os.Stderr, nil))
	s := newServer(*proxy)
	var handler http.Handler = s.handler()
	if *site != "" {
		handler = page(*site, handler)
	}
	stop, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	srv := httpServer(*listen, handler)
	go func() {
		for range time.Tick(time.Minute) {
			s.report(log)
		}
	}()
	go func() {
		<-stop.Done()
		srv.Close()
	}()
	log.Info("listening", "tls", *cert != "", "site", *site != "")
	var err error
	if *cert != "" {
		err = srv.ListenAndServeTLS(*cert, *key)
	} else {
		err = srv.ListenAndServe()
	}
	if !errors.Is(err, http.ErrServerClosed) {
		log.Error("stopped", "cause", "listen")
		os.Exit(1)
	}
}
