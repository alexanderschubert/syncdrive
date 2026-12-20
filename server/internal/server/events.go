package server

import (
	"fmt"
	"net/http"
	"sync"
	"time"
)

// hub verteilt neue Änderungsnummern an alle offenen Event-Verbindungen einer Freigabe.
type hub struct {
	mu   sync.Mutex
	subs map[string]map[chan int64]struct{}
}

func newHub() *hub { return &hub{subs: map[string]map[chan int64]struct{}{}} }

func (h *hub) subscribe(share string) chan int64 {
	ch := make(chan int64, 1) // gepuffert: ein langsamer Empfänger bremst nie den Schreiber
	h.mu.Lock()
	if h.subs[share] == nil {
		h.subs[share] = map[chan int64]struct{}{}
	}
	h.subs[share][ch] = struct{}{}
	h.mu.Unlock()
	return ch
}

func (h *hub) unsubscribe(share string, ch chan int64) {
	h.mu.Lock()
	delete(h.subs[share], ch)
	h.mu.Unlock()
}

func (h *hub) notify(share string, seq int64) {
	h.mu.Lock()
	defer h.mu.Unlock()
	for ch := range h.subs[share] {
		select {
		case <-ch: // alten, ungelesenen Wert verwerfen: nur die neueste Nummer zählt
		default:
		}
		select {
		case ch <- seq:
		default:
		}
	}
}

// events: Server-Sent Events. Je Änderung eine Zeile `data: {"seq":N}`; alle 25 s ein Kommentar,
// damit Verbindungen über Proxys nicht abreißen. Der Client holt danach die Änderungen über /changes.
func (s *Server) events(w http.ResponseWriter, r *http.Request) {
	sh := s.shares[r.PathValue("id")]
	if sh == nil {
		http.NotFound(w, r)
		return
	}
	fl, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "Streaming nicht unterstützt", http.StatusInternalServerError)
		return
	}
	ch := s.hub.subscribe(sh.name)
	defer s.hub.unsubscribe(sh.name, ch)

	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("X-Accel-Buffering", "no") // Nginx (Proxy Manager) nicht puffern lassen
	cur, _, err := s.store.Changes(r.Context(), sh.name, 1<<62)
	if err != nil {
		http.Error(w, "Datenbankfehler", http.StatusInternalServerError)
		return
	}
	fmt.Fprintf(w, "data: {\"seq\":%d}\n\n", cur) // Startstand, damit der Client sofort abgleicht
	fl.Flush()

	tick := time.NewTicker(25 * time.Second)
	defer tick.Stop()
	for {
		select {
		case <-r.Context().Done():
			return
		case seq := <-ch:
			fmt.Fprintf(w, "data: {\"seq\":%d}\n\n", seq)
		case <-tick.C:
			fmt.Fprint(w, ": ping\n\n")
		}
		fl.Flush()
	}
}
