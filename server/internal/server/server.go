// Package server implementiert die SyncDrive-API (siehe docs/API.md).
package server

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

type Config struct {
	Invite string            // Einladungscode zum Registrieren von Geräten
	Shares map[string]string // Name -> Verzeichnis
	Store  Store             // nil = Speicher (nur für Tests und Entwicklung)
}

type share struct {
	name, root string
}

type Server struct {
	cfg    Config
	store  Store
	shares map[string]*share
	hub    *hub
}

func New(cfg Config) (*Server, error) {
	if cfg.Store == nil {
		cfg.Store = NewMemStore()
	}
	s := &Server{cfg: cfg, store: cfg.Store, shares: map[string]*share{}, hub: newHub()}
	for name, root := range cfg.Shares {
		sh := &share{name: name, root: root}
		if err := s.reconcile(context.Background(), sh); err != nil {
			return nil, fmt.Errorf("Freigabe %s: %w", name, err)
		}
		s.shares[name] = sh
	}
	return s, nil
}

const trashDir = ".syncdrive-trash"

// reconcile gleicht das Dateisystem mit dem Änderungsprotokoll ab: neue oder geänderte Dateien
// (anderer Zeitstempel oder andere Größe) werden eingetragen, verschwundene als gelöscht.
// Unveränderte Dateien werden nicht neu gelesen, das hält Neustarts bei großen Freigaben schnell.
func (s *Server) reconcile(ctx context.Context, sh *share) error {
	known, err := s.store.Known(ctx, sh.name)
	if err != nil {
		return err
	}
	// Unlesbares (z. B. ein Ordner eines anderen Benutzers) wird übersprungen, nicht zum Abbruch.
	// Wichtig: Was nur nicht lesbar ist, darf nie als gelöscht gelten – sonst löschen die Geräte ihre Kopien.
	skipped := 0
	skip := func(rel string, err error) {
		skipped++
		if skipped <= 20 {
			log.Printf("Freigabe %s: übersprungen: %s (%v)", sh.name, rel, err)
		}
		delete(known, rel)
		for p := range known {
			if strings.HasPrefix(p, rel+"/") {
				delete(known, p)
			}
		}
	}
	log.Printf("Freigabe %s: lese Dateien …", sh.name)
	err = filepath.WalkDir(sh.root, func(p string, d fs.DirEntry, err error) error {
		rel, _ := filepath.Rel(sh.root, p)
		rel = filepath.ToSlash(rel)
		if err != nil {
			if p == sh.root {
				return err // ohne die Freigabe selbst geht nichts
			}
			skip(rel, err)
			if d != nil && d.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if d.IsDir() {
			if d.Name() == trashDir {
				return fs.SkipDir
			}
			return nil
		}
		if !d.Type().IsRegular() {
			return nil
		}
		st, err := d.Info()
		if err != nil {
			skip(rel, err)
			return nil
		}
		k, ok := known[rel]
		delete(known, rel)
		if ok && k.Size == st.Size() && k.MtimeNs == st.ModTime().UnixNano() {
			return nil
		}
		h, size, err := hashFile(p)
		if err != nil {
			skip(rel, err)
			return nil
		}
		if ok && k.Hash == h {
			return nil
		}
		_, err = s.store.Record(ctx, sh.name, File{Path: rel, Hash: h, Size: size, MtimeNs: st.ModTime().UnixNano()})
		return err
	})
	if err != nil {
		return err
	}
	if skipped > 0 {
		log.Printf("Freigabe %s: %d Einträge sind nicht lesbar und werden nicht synchronisiert", sh.name, skipped)
	}
	for p := range known { // in der Datenbank, aber nicht mehr auf der Platte
		if _, err := s.store.Record(ctx, sh.name, File{Path: p, Deleted: true}); err != nil {
			return err
		}
	}
	return nil
}

func hashFile(p string) (string, int64, error) {
	f, err := os.Open(p)
	if err != nil {
		return "", 0, err
	}
	defer f.Close()
	h := sha256.New()
	n, err := io.Copy(h, f)
	return hex.EncodeToString(h.Sum(nil)), n, err
}

func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", s.health)
	mux.HandleFunc("POST /v1/devices", s.register)
	mux.HandleFunc("GET /v1/shares", s.auth(s.listShares))
	mux.HandleFunc("GET /v1/shares/{id}/changes", s.auth(s.changes))
	mux.HandleFunc("GET /v1/shares/{id}/events", s.auth(s.events))
	mux.HandleFunc("GET /v1/shares/{id}/files/{path...}", s.auth(s.getFile))
	mux.HandleFunc("PUT /v1/shares/{id}/files/{path...}", s.auth(s.putFile))
	mux.HandleFunc("DELETE /v1/shares/{id}/files/{path...}", s.auth(s.deleteFile))
	// Dateimanager
	mux.HandleFunc("GET /v1/shares/{id}/list", s.auth(s.listDir))
	mux.HandleFunc("POST /v1/shares/{id}/folders/{path...}", s.auth(s.makeFolder))
	mux.HandleFunc("POST /v1/shares/{id}/move", s.auth(s.move))
	mux.HandleFunc("POST /v1/shares/{id}/restore", s.auth(s.restore))
	return mux
}

func (s *Server) auth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tok := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		ok, err := s.store.CheckToken(r.Context(), tok)
		if err != nil {
			http.Error(w, "Datenbankfehler", http.StatusInternalServerError)
			return
		}
		if tok == "" || !ok {
			http.Error(w, "nicht angemeldet", http.StatusUnauthorized)
			return
		}
		next(w, r)
	}
}

func (s *Server) register(w http.ResponseWriter, r *http.Request) {
	var req struct{ Invite, Name string }
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&req) != nil {
		http.Error(w, "ungültige Anfrage", http.StatusBadRequest)
		return
	}
	if subtle.ConstantTimeCompare([]byte(req.Invite), []byte(s.cfg.Invite)) != 1 {
		http.Error(w, "falscher Einladungscode", http.StatusForbidden)
		return
	}
	tok, err := s.store.Register(r.Context(), req.Name)
	if err != nil {
		http.Error(w, "Datenbankfehler", http.StatusInternalServerError)
		return
	}
	writeJSON(w, map[string]string{"token": tok})
}

func (s *Server) listShares(w http.ResponseWriter, _ *http.Request) {
	names := []string{}
	for n := range s.shares {
		names = append(names, n)
	}
	sort.Strings(names)
	writeJSON(w, map[string]any{"shares": names})
}

func (s *Server) changes(w http.ResponseWriter, r *http.Request) {
	sh := s.shares[r.PathValue("id")]
	if sh == nil {
		http.NotFound(w, r)
		return
	}
	since, _ := strconv.ParseInt(r.URL.Query().Get("since"), 10, 64)
	cur, out, err := s.store.Changes(r.Context(), sh.name, since)
	if err != nil {
		http.Error(w, "Datenbankfehler", http.StatusInternalServerError)
		return
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Seq < out[j].Seq })
	writeJSON(w, map[string]any{"seq": cur, "changes": out})
}

var errBadPath = errors.New("ungültiger Pfad")

// resolve bildet einen relativen API-Pfad sicher auf das Dateisystem ab.
func (sh *share) resolve(rel string) (clean, abs string, err error) {
	if rel == "" || strings.ContainsRune(rel, 0) || strings.Contains(rel, "\\") {
		return "", "", errBadPath
	}
	for _, seg := range strings.Split(rel, "/") {
		if seg == ".." || seg == "." || seg == "" {
			return "", "", errBadPath
		}
	}
	clean = path.Clean(rel)
	if strings.HasPrefix(clean, trashDir) {
		return "", "", errBadPath
	}
	abs = filepath.Join(sh.root, filepath.FromSlash(clean))
	if !sh.inside(abs) {
		return "", "", errBadPath
	}
	return clean, abs, nil
}

// inside prüft, dass auch nach dem Auflösen symbolischer Links nichts außerhalb der Freigabe erreicht wird.
// Für noch nicht vorhandene Pfade zählt der nächste vorhandene Ordner darüber.
func (sh *share) inside(abs string) bool {
	root, err := filepath.EvalSymlinks(sh.root)
	if err != nil {
		return false
	}
	for p := abs; ; p = filepath.Dir(p) {
		real, err := filepath.EvalSymlinks(p)
		if err == nil {
			return real == root || strings.HasPrefix(real, root+string(filepath.Separator))
		}
		if _, lerr := os.Lstat(p); lerr == nil || p == filepath.Dir(p) {
			return false // ein Link ins Leere, oder oberhalb ist nichts mehr
		}
	}
}

func (s *Server) lookup(w http.ResponseWriter, r *http.Request) (*share, string, string, bool) {
	sh := s.shares[r.PathValue("id")]
	if sh == nil {
		http.NotFound(w, r)
		return nil, "", "", false
	}
	clean, abs, err := sh.resolve(r.PathValue("path"))
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return nil, "", "", false
	}
	return sh, clean, abs, true
}

func (s *Server) getFile(w http.ResponseWriter, r *http.Request) {
	_, _, abs, ok := s.lookup(w, r)
	if !ok {
		return
	}
	f, err := os.Open(abs)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil || st.IsDir() {
		http.NotFound(w, r)
		return
	}
	http.ServeContent(w, r, "", st.ModTime(), f) // unterstützt Range
}

func (s *Server) putFile(w http.ResponseWriter, r *http.Request) {
	sh, clean, abs, ok := s.lookup(w, r)
	if !ok {
		return
	}
	cur, _, err := hashFile(abs)
	exists := err == nil
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		// Es gibt dort etwas, das der Server nicht lesen darf: nie überschreiben
		http.Error(w, "Am Ziel liegt etwas, das der Server nicht lesen darf", http.StatusForbidden)
		return
	}
	if im := r.Header.Get("If-Match"); im != "" {
		if (im == "none" && exists) || (im != "none" && (!exists || im != cur)) {
			http.Error(w, "Datei wurde inzwischen geändert", http.StatusPreconditionFailed)
			return
		}
	}
	if err := os.MkdirAll(filepath.Dir(abs), 0o755); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	tmp, err := os.CreateTemp(filepath.Dir(abs), ".upload-*")
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	defer os.Remove(tmp.Name())
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(tmp, h), r.Body)
	if cerr := tmp.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		http.Error(w, "Übertragung abgebrochen", http.StatusBadRequest)
		return
	}
	if err := os.Rename(tmp.Name(), abs); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	var mtime int64
	if st, err := os.Stat(abs); err == nil {
		mtime = st.ModTime().UnixNano()
	}
	c, err := s.store.Record(r.Context(), sh.name, File{Path: clean, Hash: hex.EncodeToString(h.Sum(nil)), Size: n, MtimeNs: mtime})
	if err != nil {
		http.Error(w, "Datenbankfehler", http.StatusInternalServerError)
		return
	}
	s.hub.notify(sh.name, c.Seq)
	writeJSON(w, c)
}

// deleteFile verschiebt eine Datei oder einen ganzen Ordner in den Papierkorb der Freigabe.
func (s *Server) deleteFile(w http.ResponseWriter, r *http.Request) {
	sh, clean, abs, ok := s.lookup(w, r)
	if !ok {
		return
	}
	if _, err := os.Lstat(abs); err != nil {
		http.NotFound(w, r)
		return
	}
	// Erst festhalten, welche Dateien betroffen sind: nach dem Verschieben sind sie nicht mehr dort.
	files, err := filesUnder(abs, clean)
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	stamp := time.Now().UTC().Format("20060102T150405.000000000")
	dest := filepath.Join(sh.root, trashDir, stamp, filepath.FromSlash(clean))
	if err := os.MkdirAll(filepath.Dir(dest), 0o755); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	if err := os.Rename(abs, dest); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	var last Change
	for _, f := range files {
		c, err := s.store.Record(r.Context(), sh.name, File{Path: f, Deleted: true})
		if err != nil {
			http.Error(w, "Datenbankfehler", http.StatusInternalServerError)
			return
		}
		last = c
	}
	if len(files) > 0 {
		s.hub.notify(sh.name, last.Seq)
	}
	writeJSON(w, map[string]any{"seq": last.Seq, "path": clean, "deleted": true, "trash": stamp})
}

func (s *Server) health(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()
	if err := s.store.Ping(ctx); err != nil {
		http.Error(w, "Datenbank nicht erreichbar", http.StatusServiceUnavailable)
		return
	}
	_, _ = io.WriteString(w, "ok\n")
}

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(v)
}
