// Package main is the server that introduces a browser and a phone
// (docs/MEET.md). It passes sealed notes it cannot read and stores nothing.
package main

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"
)

const (
	maxNote       = 8 << 10
	inviteLife    = 2 * time.Minute
	answerWait    = 15 * time.Second
	pollWait      = 25 * time.Second
	heartbeat     = 4 * time.Minute
	invitesPerMin = 10
	notesPerMin   = 30
	maxInvites    = 20_000
	maxPhones     = 100_000
	maxStreams    = 20 // phones registered from one address
)

type invite struct {
	offer    []byte
	taken    bool // a phone has read the offer
	answer   []byte
	answered chan struct{} // closed with answer set
}

type delivery struct {
	Reply string `json:"r"`
	Note  string `json:"n"`
}

type phone struct {
	notes chan delivery
	gone  chan struct{}
}

type server struct {
	mu      sync.Mutex
	invites map[string]*invite
	phones  map[string]*phone
	replies map[string]chan []byte
	streams map[string]int
	limits  limiter

	addr func(*http.Request) string
	now  func() time.Time
	// Shortened by the tests.
	inviteLife, answerWait, pollWait, heartbeat time.Duration
	count                                       counters
}

func newServer(proxyHeader string) *server {
	s := &server{
		invites: map[string]*invite{}, phones: map[string]*phone{}, replies: map[string]chan []byte{},
		streams: map[string]int{}, limits: limiter{seen: map[string]*window{}}, now: time.Now,
		inviteLife: inviteLife, answerWait: answerWait, pollWait: pollWait, heartbeat: heartbeat,
	}
	s.addr = func(r *http.Request) string { return clientAddr(r, proxyHeader) }
	return s
}

func (s *server) handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /v1/invites", s.createInvite)
	mux.HandleFunc("GET /v1/invites/{id}/answer", s.awaitAnswer)
	mux.HandleFunc("GET /v1/invites/{id}/offer", s.takeOffer)
	mux.HandleFunc("POST /v1/invites/{id}/answer", s.giveAnswer)
	mux.HandleFunc("GET /v1/phone", s.phoneStream)
	mux.HandleFunc("POST /v1/phones/{id}/notes", s.sendNote)
	mux.HandleFunc("POST /v1/replies/{id}", s.reply)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		// Any page may call: nothing here rests on a cookie or an origin.
		h.Set("Access-Control-Allow-Origin", "*")
		h.Set("Cache-Control", "no-store")
		h.Set("X-Content-Type-Options", "nosniff")
		if r.Method == http.MethodOptions {
			h.Set("Access-Control-Allow-Methods", "GET, POST")
			h.Set("Access-Control-Max-Age", "86400")
			w.WriteHeader(http.StatusNoContent)
			return
		}
		mux.ServeHTTP(w, r)
	})
}

// ---- a first meeting ----------------------------------------------------------

func (s *server) createInvite(w http.ResponseWriter, r *http.Request) {
	offer, ok := s.note(w, r)
	if !ok || !s.allow(w, "invite:"+s.addr(r), invitesPerMin) {
		return
	}
	id := newID()
	inv := &invite{offer: offer, answered: make(chan struct{})}
	s.mu.Lock()
	if len(s.invites) >= maxInvites {
		s.mu.Unlock()
		s.refuse(w, http.StatusServiceUnavailable)
		return
	}
	s.invites[id] = inv
	s.mu.Unlock()
	time.AfterFunc(s.inviteLife, func() {
		s.mu.Lock()
		delete(s.invites, id)
		s.mu.Unlock()
	})
	s.count.invites.Add(1)
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusCreated)
	json.NewEncoder(w).Encode(map[string]any{"invite": id, "seconds": int(s.inviteLife.Seconds())})
}

func (s *server) invite(id string) *invite {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.invites[id]
}

// awaitAnswer holds the browser's request until the phone answers. 204 means ask
// again; 404 that the invitation is over.
func (s *server) awaitAnswer(w http.ResponseWriter, r *http.Request) {
	inv := s.invite(r.PathValue("id"))
	if inv == nil {
		s.refuse(w, http.StatusNotFound)
		return
	}
	hold(w)
	select {
	case <-inv.answered:
		s.writeNote(w, inv.answer)
	case <-time.After(s.pollWait):
		w.WriteHeader(http.StatusNoContent)
	case <-r.Context().Done():
	}
}

// takeOffer hands the offer out once: an invitation is for one phone.
func (s *server) takeOffer(w http.ResponseWriter, r *http.Request) {
	if !s.allow(w, "note:"+s.addr(r), notesPerMin) {
		return
	}
	s.mu.Lock()
	inv := s.invites[r.PathValue("id")]
	first := inv != nil && !inv.taken
	if first {
		inv.taken = true
	}
	s.mu.Unlock()
	switch {
	case inv == nil:
		s.refuse(w, http.StatusNotFound)
	case !first:
		s.refuse(w, http.StatusConflict)
	default:
		s.writeNote(w, inv.offer)
	}
}

func (s *server) giveAnswer(w http.ResponseWriter, r *http.Request) {
	answer, ok := s.note(w, r)
	if !ok {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	inv := s.invites[r.PathValue("id")]
	if inv == nil {
		s.refuse(w, http.StatusNotFound)
		return
	}
	if !inv.taken || inv.answer != nil {
		s.refuse(w, http.StatusConflict)
		return
	}
	inv.answer = answer
	close(inv.answered)
	w.WriteHeader(http.StatusNoContent)
}

// ---- meeting again ------------------------------------------------------------

// phoneStream is a phone's one idle connection: a line of JSON for each note, an
// empty line every few minutes. The phone's address here is a hash of its bearer
// secret, so only the phone can listen on it. A newer stream replaces an older.
func (s *server) phoneStream(w http.ResponseWriter, r *http.Request) {
	secret, found := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	raw, err := base64.RawURLEncoding.DecodeString(secret)
	if !found || err != nil || len(raw) != 32 {
		s.refuse(w, http.StatusUnauthorized)
		return
	}
	id, from := boxID(raw), s.addr(r)
	if !s.allow(w, "phone:"+from, notesPerMin) {
		return
	}
	me := &phone{notes: make(chan delivery, 4), gone: make(chan struct{})}
	s.mu.Lock()
	if s.streams[from] >= maxStreams || len(s.phones) >= maxPhones {
		s.mu.Unlock()
		s.refuse(w, http.StatusTooManyRequests)
		return
	}
	s.streams[from]++
	if old := s.phones[id]; old != nil {
		close(old.gone)
	}
	s.phones[id] = me
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		if s.phones[id] == me {
			delete(s.phones, id)
		}
		if s.streams[from]--; s.streams[from] == 0 {
			delete(s.streams, from)
		}
		s.mu.Unlock()
	}()

	hold(w)
	out := http.NewResponseController(w)
	w.Header().Set("Content-Type", "application/x-ndjson")
	w.Header().Set("X-Accel-Buffering", "no")
	send := func(line []byte) bool {
		out.SetWriteDeadline(time.Now().Add(10 * time.Second))
		_, err := w.Write(append(line, '\n'))
		return err == nil && out.Flush() == nil
	}
	if !send(nil) {
		return
	}
	beat := time.NewTicker(s.heartbeat)
	defer beat.Stop()
	for {
		select {
		case d := <-me.notes:
			line, _ := json.Marshal(d)
			if !send(line) {
				return
			}
		case <-beat.C:
			if !send(nil) {
				return
			}
		case <-me.gone:
			return
		case <-r.Context().Done():
			return
		}
	}
}

// sendNote passes a browser's note to a phone and returns the phone's answer. A
// phone that is not here and one that does not answer look the same: 404.
func (s *server) sendNote(w http.ResponseWriter, r *http.Request) {
	note, ok := s.note(w, r)
	if !ok || !s.allow(w, "note:"+s.addr(r), notesPerMin) || !s.allow(w, "box:"+r.PathValue("id"), notesPerMin) {
		return
	}
	id := newID()
	answer := make(chan []byte, 1)
	s.mu.Lock()
	to := s.phones[r.PathValue("id")]
	if to != nil {
		s.replies[id] = answer
	}
	s.mu.Unlock()
	if to == nil {
		s.refuse(w, http.StatusNotFound)
		return
	}
	defer func() {
		s.mu.Lock()
		delete(s.replies, id)
		s.mu.Unlock()
	}()
	select {
	case to.notes <- delivery{Reply: id, Note: base64.StdEncoding.EncodeToString(note)}:
	default:
		s.refuse(w, http.StatusTooManyRequests)
		return
	}
	s.count.notes.Add(1)
	hold(w)
	select {
	case a := <-answer:
		s.writeNote(w, a)
	case <-time.After(s.answerWait):
		s.refuse(w, http.StatusNotFound)
	case <-r.Context().Done():
	}
}

func (s *server) reply(w http.ResponseWriter, r *http.Request) {
	answer, ok := s.note(w, r)
	if !ok {
		return
	}
	id := r.PathValue("id")
	s.mu.Lock()
	to := s.replies[id]
	delete(s.replies, id)
	s.mu.Unlock()
	if to == nil {
		s.refuse(w, http.StatusNotFound)
		return
	}
	to <- answer
	w.WriteHeader(http.StatusNoContent)
}

// ---- parts --------------------------------------------------------------------

func (s *server) note(w http.ResponseWriter, r *http.Request) ([]byte, bool) {
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxNote))
	var big *http.MaxBytesError
	switch {
	case errors.As(err, &big):
		s.refuse(w, http.StatusRequestEntityTooLarge)
	case err != nil || len(body) == 0:
		s.refuse(w, http.StatusBadRequest)
	default:
		return body, true
	}
	return nil, false
}

func (s *server) writeNote(w http.ResponseWriter, note []byte) {
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Write(note)
}

func (s *server) refuse(w http.ResponseWriter, status int) {
	s.count.refused(status)
	w.WriteHeader(status)
}

func (s *server) allow(w http.ResponseWriter, key string, perMinute int) bool {
	if s.limits.take(key, perMinute, s.now()) {
		return true
	}
	w.Header().Set("Retry-After", "60")
	s.refuse(w, http.StatusTooManyRequests)
	return false
}

// hold lets a request wait past the server's read timeout: net/http would cancel it.
func hold(w http.ResponseWriter) { http.NewResponseController(w).SetReadDeadline(time.Time{}) }

func newID() string {
	b := make([]byte, 16)
	rand.Read(b)
	return base64.RawURLEncoding.EncodeToString(b)
}

func boxID(secret []byte) string {
	sum := sha256.Sum256(append([]byte("contigua-meet-v1"), secret...))
	return base64.RawURLEncoding.EncodeToString(sum[:16])
}

// clientAddr is what the limits count by: an IPv4 address or an IPv6 /64, since
// one computer has a whole /64 to itself. header is the proxy's, when there is one.
func clientAddr(r *http.Request, header string) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	if header != "" {
		// The last entry is the one our own proxy added.
		parts := strings.Split(r.Header.Get(header), ",")
		if v := strings.TrimSpace(parts[len(parts)-1]); v != "" {
			host = v
		}
	}
	ip := net.ParseIP(host)
	if ip == nil {
		return host
	}
	if ip.To4() == nil {
		return ip.Mask(net.CIDRMask(64, 128)).String()
	}
	return ip.String()
}

// limiter counts uses in fixed one-minute windows.
type limiter struct {
	mu    sync.Mutex
	seen  map[string]*window
	swept time.Time
}

type window struct {
	start time.Time
	n     int
}

func (l *limiter) take(key string, max int, now time.Time) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	if now.Sub(l.swept) > time.Minute {
		for k, w := range l.seen {
			if now.Sub(w.start) >= time.Minute {
				delete(l.seen, k)
			}
		}
		l.swept = now
	}
	w := l.seen[key]
	if w == nil || now.Sub(w.start) >= time.Minute {
		w = &window{start: now}
		l.seen[key] = w
	}
	w.n++
	return w.n <= max
}
