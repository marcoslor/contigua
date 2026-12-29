package main

import (
	"bufio"
	"bytes"
	"encoding/base64"
	"encoding/json"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

type rig struct {
	*testing.T
	s   *server
	url string
}

// start runs the server as main does, on a real port with its real timeouts.
func start(t *testing.T, tune func(*server, *http.Server)) *rig {
	s := newServer("X-Test-Addr")
	srv := httpServer("", s.handler())
	if tune != nil {
		tune(s, srv)
	}
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	go srv.Serve(l)
	t.Cleanup(func() { srv.Close() })
	return &rig{t, s, "http://" + l.Addr().String()}
}

func (r *rig) do(method, path, from string, body []byte) (int, []byte) {
	r.Helper()
	req, _ := http.NewRequest(method, r.url+path, bytes.NewReader(body))
	req.Header.Set("X-Test-Addr", from)
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		r.Fatal(err)
	}
	defer res.Body.Close()
	out, _ := io.ReadAll(res.Body)
	return res.StatusCode, out
}

func (r *rig) want(status int, method, path string, body []byte) []byte {
	r.Helper()
	got, out := r.do(method, path, "192.0.2.1", body)
	if got != status {
		r.Fatalf("%s %s: %d, want %d", method, path, got, status)
	}
	return out
}

func (r *rig) invite(offer string) string {
	r.Helper()
	var made struct{ Invite string }
	json.Unmarshal(r.want(201, "POST", "/v1/invites", []byte(offer)), &made)
	return made.Invite
}

// phone opens the idle stream; next returns its next note.
func (r *rig) phone(secret []byte) (id string, next func() (delivery, error), hangUp func()) {
	r.Helper()
	req, _ := http.NewRequest("GET", r.url+"/v1/phone", nil)
	req.Header.Set("Authorization", "Bearer "+base64.RawURLEncoding.EncodeToString(secret))
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		r.Fatal(err)
	}
	if res.StatusCode != 200 {
		r.Fatalf("phone: %d", res.StatusCode)
	}
	lines := bufio.NewReader(res.Body)
	lines.ReadString('\n') // registered
	return boxID(secret), func() (delivery, error) {
		for {
			line, err := lines.ReadString('\n')
			if err != nil {
				return delivery{}, err
			}
			if line = strings.TrimSpace(line); line != "" {
				var d delivery
				return d, json.Unmarshal([]byte(line), &d)
			}
		}
	}, func() { res.Body.Close() }
}

func TestAFirstMeeting(t *testing.T) { // WEB-3, WEB-35
	r := start(t, nil)
	id := r.invite("offer")
	got := make(chan []byte)
	go func() { _, b := r.do("GET", "/v1/invites/"+id+"/answer", "192.0.2.1", nil); got <- b }()
	r.want(409, "POST", "/v1/invites/"+id+"/answer", []byte("early")) // nobody has read the offer
	if o := r.want(200, "GET", "/v1/invites/"+id+"/offer", nil); string(o) != "offer" {
		t.Fatalf("offer %q", o)
	}
	r.want(409, "GET", "/v1/invites/"+id+"/offer", nil) // one phone
	r.want(204, "POST", "/v1/invites/"+id+"/answer", []byte("answer"))
	r.want(409, "POST", "/v1/invites/"+id+"/answer", []byte("again"))
	if b := <-got; string(b) != "answer" {
		t.Fatalf("answer %q", b)
	}
}

func TestAnInvitationEnds(t *testing.T) {
	r := start(t, func(s *server, _ *http.Server) { s.inviteLife = 50 * time.Millisecond })
	id := r.invite("offer")
	time.Sleep(150 * time.Millisecond)
	r.want(404, "GET", "/v1/invites/"+id+"/offer", nil)
	r.want(404, "GET", "/v1/invites/"+id+"/answer", nil)
	r.want(404, "POST", "/v1/invites/"+id+"/answer", []byte("x"))
}

func TestAWaitOutlivesTheReadTimeout(t *testing.T) {
	r := start(t, func(s *server, srv *http.Server) {
		srv.ReadTimeout = 50 * time.Millisecond
		s.pollWait = 200 * time.Millisecond
	})
	id := r.invite("offer")
	r.want(204, "GET", "/v1/invites/"+id+"/answer", nil)
}

func TestAPhoneAnswersAgain(t *testing.T) { // WEB-11
	r := start(t, nil)
	id, next, _ := r.phone(bytes.Repeat([]byte{7}, 32))
	for _, word := range []string{"one", "two"} {
		go func() {
			d, err := next()
			note, _ := base64.StdEncoding.DecodeString(d.Note)
			if err == nil {
				r.do("POST", "/v1/replies/"+d.Reply, "192.0.2.9", append(note, '!'))
			}
		}()
		if a := r.want(200, "POST", "/v1/phones/"+id+"/notes", []byte(word)); string(a) != word+"!" {
			t.Fatalf("answer %q", a)
		}
	}
}

func TestAPhoneThatIsAwayOrSilentLooksTheSame(t *testing.T) {
	r := start(t, func(s *server, _ *http.Server) { s.answerWait = 50 * time.Millisecond })
	r.want(404, "POST", "/v1/phones/nobody/notes", []byte("x"))
	id, next, hangUp := r.phone(bytes.Repeat([]byte{1}, 32))
	r.want(404, "POST", "/v1/phones/"+id+"/notes", []byte("x"))
	d, _ := next()
	r.want(404, "POST", "/v1/replies/"+d.Reply, []byte("late"))
	hangUp()
	for range 100 {
		r.s.mu.Lock()
		n := len(r.s.phones) + len(r.s.streams) + len(r.s.replies)
		r.s.mu.Unlock()
		if n == 0 {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("a phone that hung up is still held")
}

func TestANewStreamReplacesTheOld(t *testing.T) {
	r := start(t, nil)
	secret := bytes.Repeat([]byte{2}, 32)
	_, old, _ := r.phone(secret)
	id, next, _ := r.phone(secret)
	if _, err := old(); err == nil {
		t.Fatal("the old stream went on")
	}
	go func() { d, _ := next(); r.do("POST", "/v1/replies/"+d.Reply, "192.0.2.9", []byte("new")) }()
	if a := r.want(200, "POST", "/v1/phones/"+id+"/notes", []byte("x")); string(a) != "new" {
		t.Fatalf("answer %q", a)
	}
}

func TestOnlyTheSecretOpensAStream(t *testing.T) {
	r := start(t, nil)
	for _, h := range []string{"", "Bearer ", "Bearer short", "Basic " + strings.Repeat("A", 43), "Bearer " + boxID(make([]byte, 32))} {
		req, _ := http.NewRequest("GET", r.url+"/v1/phone", nil)
		req.Header.Set("Authorization", h)
		res, err := http.DefaultClient.Do(req)
		if err != nil || res.StatusCode != 401 {
			t.Fatalf("%q: %v %v", h, res, err)
		}
	}
}

func TestHeartbeat(t *testing.T) {
	r := start(t, func(s *server, _ *http.Server) { s.heartbeat = 20 * time.Millisecond })
	req, _ := http.NewRequest("GET", r.url+"/v1/phone", nil)
	req.Header.Set("Authorization", "Bearer "+base64.RawURLEncoding.EncodeToString(make([]byte, 32)))
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	three := make([]byte, 3)
	if _, err := io.ReadFull(res.Body, three); err != nil || string(three) != "\n\n\n" {
		t.Fatalf("%q %v", three, err)
	}
	res.Body.Close()
}

func TestMalformedNotes(t *testing.T) { // WEB-36
	r := start(t, nil)
	r.want(400, "POST", "/v1/invites", nil)
	r.want(413, "POST", "/v1/invites", make([]byte, maxNote+1))
	r.want(201, "POST", "/v1/invites", make([]byte, maxNote))
	r.want(404, "GET", "/v1/invites/%2e%2e/offer", nil)
	r.want(404, "GET", "/", nil)
	r.want(405, "PUT", "/v1/invites", []byte("x"))
}

func TestLimits(t *testing.T) { // WEB-36
	r := start(t, nil)
	clock := time.Now()
	var mu sync.Mutex
	r.s.now = func() time.Time { mu.Lock(); defer mu.Unlock(); return clock }
	count := func(n int, method, path string, from func(int) string, body []byte) (refused int) {
		for i := range n {
			if code, _ := r.do(method, path, from(i), body); code == 429 {
				refused++
			}
		}
		return
	}
	one := func(int) string { return "2001:db8::1" }
	block := func(i int) string { return "2001:db8::" + string(rune('a'+i%6)) }
	if n := count(invitesPerMin+3, "POST", "/v1/invites", one, []byte("x")); n != 3 {
		t.Fatalf("%d invitations refused", n)
	}
	if n := count(2, "POST", "/v1/invites", block, []byte("x")); n != 2 {
		t.Fatalf("a neighbour in the same /64 was not counted: %d", n)
	}
	if n := count(1, "POST", "/v1/invites", func(int) string { return "192.0.2.77" }, []byte("x")); n != 0 {
		t.Fatal("one address's limit kept another out")
	}
	mu.Lock()
	clock = clock.Add(time.Minute)
	mu.Unlock()
	if n := count(1, "POST", "/v1/invites", one, []byte("x")); n != 0 {
		t.Fatal("the limit did not end")
	}
	// Notes to one phone, from many addresses.
	many := func(i int) string { return net.IPv4(198, 51, 100, byte(i)).String() }
	if n := count(notesPerMin+5, "POST", "/v1/phones/box/notes", many, []byte("x")); n != 5 {
		t.Fatalf("%d notes to one phone refused", n)
	}
	// Streams from one address.
	r.s.limits = limiter{seen: map[string]*window{}}
	for i := range maxStreams {
		r.phone(bytes.Repeat([]byte{byte(i + 10)}, 32))
	}
	req, _ := http.NewRequest("GET", r.url+"/v1/phone", nil)
	req.Header.Set("Authorization", "Bearer "+base64.RawURLEncoding.EncodeToString(make([]byte, 32)))
	if res, err := http.DefaultClient.Do(req); err != nil || res.StatusCode != 429 {
		t.Fatalf("one stream too many: %v %v", res, err)
	}
}

func TestTheLogNamesNobody(t *testing.T) { // WEB-35
	r := start(t, nil)
	id := r.invite("a-secret-note")
	r.want(404, "GET", "/v1/invites/unknown/offer", nil)
	var out bytes.Buffer
	r.s.report(slog.New(slog.NewJSONHandler(&out, nil)))
	for _, word := range []string{id, "secret", "192.0.2", "127.0.0", "unknown"} {
		if strings.Contains(out.String(), word) {
			t.Fatalf("the log holds %q", word)
		}
	}
	if !strings.Contains(out.String(), `"invites":1`) || !strings.Contains(out.String(), `"404":1`) {
		t.Fatal(out.String())
	}
}

func TestThePageIsSentWithItsPolicy(t *testing.T) { // WEB-37
	s := newServer("")
	srv := httpServer("", page(t.TempDir(), s.handler()))
	l, _ := net.Listen("tcp", "127.0.0.1:0")
	go srv.Serve(l)
	defer srv.Close()
	res, err := http.Get("http://" + l.Addr().String() + "/")
	if err != nil {
		t.Fatal(err)
	}
	if p := res.Header.Get("Content-Security-Policy"); !strings.Contains(p, "frame-ancestors 'none'") || strings.Contains(p, "unsafe") {
		t.Fatal(p)
	}
	res, _ = http.Post("http://"+l.Addr().String()+"/v1/invites", "", strings.NewReader("x"))
	if res.StatusCode != 201 {
		t.Fatal(res.StatusCode)
	}
}

func TestThePagesAddresses(t *testing.T) { // WEB-2, WEB-26
	dir := t.TempDir()
	for _, name := range []string{"home", "p"} {
		if err := os.MkdirAll(filepath.Join(dir, name), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, name, "index.html"), []byte(name), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	h := page(dir, newServer("").handler())
	for _, c := range []struct {
		path string
		code int
		body string
	}{
		{"/", 302, ""},
		{"/home/", 200, "home"},
		{"/p", 200, "p"},
		{"/p/", 200, "p"},
		{"/a/k7k7k7k7k7k7k7k7k7k7k7/", 200, "home"},
		{"/a/short/", 404, ""},
		{"/a/k7k7k7k7k7k7k7k7k7k7k7/x", 404, ""},
		{"/other", 404, ""},
	} {
		w := httptest.NewRecorder()
		h.ServeHTTP(w, httptest.NewRequest("GET", c.path, nil))
		if w.Code != c.code || (c.body != "" && w.Body.String() != c.body) {
			t.Errorf("%s: %d %q", c.path, w.Code, w.Body.String())
		}
	}
}

func TestThePhonesID(t *testing.T) { // the phone derives the same one (MeetClientTest.kt)
	if id := boxID(bytes.Repeat([]byte{5}, 32)); id != "P8Xmt0tWLg_GBK4HlXEOVw" {
		t.Fatal(id)
	}
}
