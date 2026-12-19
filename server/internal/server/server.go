// Package server implementiert die SyncDrive-API (siehe docs/API.md).
package server

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

type Config struct {
	Invite string            // Einladungscode zum Registrieren von Geräten
	Shares map[string]string // Name -> Verzeichnis
}

// Change ist ein Eintrag im Änderungsprotokoll einer Freigabe.
type Change struct {
	Seq     int64  `json:"seq"`
	Path    string `json:"path"`
	Hash    string `json:"hash,omitempty"`
	Size    int64  `json:"size,omitempty"`
	Deleted bool   `json:"deleted,omitempty"`
}

type share struct {
	name, root string
	mu         sync.Mutex
	seq        int64
	latest     map[string]Change // letzter Eintrag je Pfad
}

type Server struct {
	cfg    Config
	mu     sync.Mutex
	tokens map[string]string // Token -> Gerätename
	shares map[string]*share
}

func New(cfg Config) (*Server, error) {
	s := &Server{cfg: cfg, tokens: map[string]string{}, shares: map[string]*share{}}
	for name, root := range cfg.Shares {
		sh := &share{name: name, root: root, latest: map[string]Change{}}
		if err := sh.scan(); err != nil {
			return nil, err
		}
		s.shares[name] = sh
	}
	return s, nil
}

func (sh *share) scan() error {
	return filepath.WalkDir(sh.root, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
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
		rel, _ := filepath.Rel(sh.root, p)
		h, size, err := hashFile(p)
		if err != nil {
			return err
		}
		sh.record(filepath.ToSlash(rel), h, size, false)
		return nil
	})
}

const trashDir = ".syncdrive-trash"

func (sh *share) record(p, hash string, size int64, deleted bool) Change {
	sh.mu.Lock()
	defer sh.mu.Unlock()
	sh.seq++
	c := Change{Seq: sh.seq, Path: p, Hash: hash, Size: size, Deleted: deleted}
	sh.latest[p] = c
	return c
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
	mux.HandleFunc("POST /v1/devices", s.register)
	mux.HandleFunc("GET /v1/shares", s.auth(s.listShares))
	mux.HandleFunc("GET /v1/shares/{id}/changes", s.auth(s.changes))
	mux.HandleFunc("GET /v1/shares/{id}/files/{path...}", s.auth(s.getFile))
	mux.HandleFunc("PUT /v1/shares/{id}/files/{path...}", s.auth(s.putFile))
	mux.HandleFunc("DELETE /v1/shares/{id}/files/{path...}", s.auth(s.deleteFile))
	return mux
}

func (s *Server) auth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		tok := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		s.mu.Lock()
		_, ok := s.tokens[tok]
		s.mu.Unlock()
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
	b := make([]byte, 32)
	_, _ = rand.Read(b)
	tok := hex.EncodeToString(b)
	s.mu.Lock()
	s.tokens[tok] = req.Name
	s.mu.Unlock()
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
	sh.mu.Lock()
	out := []Change{}
	for _, c := range sh.latest {
		if c.Seq > since {
			out = append(out, c)
		}
	}
	cur := sh.seq
	sh.mu.Unlock()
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
	return clean, filepath.Join(sh.root, filepath.FromSlash(clean)), nil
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
	writeJSON(w, sh.record(clean, hex.EncodeToString(h.Sum(nil)), n, false))
}

func (s *Server) deleteFile(w http.ResponseWriter, r *http.Request) {
	sh, clean, abs, ok := s.lookup(w, r)
	if !ok {
		return
	}
	if _, err := os.Stat(abs); err != nil {
		http.NotFound(w, r)
		return
	}
	dest := filepath.Join(sh.root, trashDir, time.Now().UTC().Format("20060102T150405.000"), filepath.FromSlash(clean))
	if err := os.MkdirAll(filepath.Dir(dest), 0o755); err == nil {
		err = os.Rename(abs, dest)
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
	}
	writeJSON(w, sh.record(clean, "", 0, true))
}

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(v)
}
