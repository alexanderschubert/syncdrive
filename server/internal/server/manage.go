package server

import (
	"encoding/json"
	"io/fs"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// Entry ist ein Eintrag in einem Ordner, direkt aus dem Dateisystem (auch leere Ordner).
type Entry struct {
	Name  string    `json:"name"`
	Dir   bool      `json:"dir"`
	Size  int64     `json:"size"`
	Mtime time.Time `json:"mtime"`
}

// hidden: interne Ordner und halbfertige Uploads.
func hidden(name string) bool {
	return name == trashDir || strings.HasPrefix(name, ".upload-")
}

// filesUnder liefert die Freigabe-Pfade aller regulären Dateien unter abs (abs selbst, wenn es eine Datei ist).
func filesUnder(abs, rel string) ([]string, error) {
	var out []string
	err := filepath.WalkDir(abs, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.Type().IsRegular() && !strings.HasPrefix(d.Name(), ".upload-") {
			sub, _ := filepath.Rel(abs, p)
			out = append(out, path.Join(rel, filepath.ToSlash(sub)))
		}
		return nil
	})
	return out, err
}

func (s *Server) shareFor(w http.ResponseWriter, r *http.Request) *share {
	sh := s.shares[r.PathValue("id")]
	if sh == nil {
		http.NotFound(w, r)
	}
	return sh
}

// listDir: GET /v1/shares/{id}/list?path=Ordner ("" = Wurzel).
func (s *Server) listDir(w http.ResponseWriter, r *http.Request) {
	sh := s.shareFor(w, r)
	if sh == nil {
		return
	}
	abs := sh.root
	if rel := r.URL.Query().Get("path"); rel != "" {
		_, a, err := sh.resolve(rel)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		abs = a
	}
	items, err := os.ReadDir(abs)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	out := []Entry{}
	for _, it := range items {
		if hidden(it.Name()) || !(it.IsDir() || it.Type().IsRegular()) {
			continue // auch symbolische Links bleiben außen vor
		}
		info, err := it.Info()
		if err != nil {
			continue // inzwischen verschwunden
		}
		e := Entry{Name: it.Name(), Dir: it.IsDir(), Mtime: info.ModTime().UTC().Truncate(time.Second)}
		if !e.Dir {
			e.Size = info.Size()
		}
		out = append(out, e)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Dir != out[j].Dir {
			return out[i].Dir
		}
		return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name)
	})
	writeJSON(w, map[string]any{"entries": out})
}

func (s *Server) makeFolder(w http.ResponseWriter, r *http.Request) {
	_, _, abs, ok := s.lookup(w, r)
	if !ok {
		return
	}
	if _, err := os.Lstat(abs); err == nil {
		http.Error(w, "Gibt es schon", http.StatusConflict)
		return
	}
	if err := os.Mkdir(abs, 0o755); err != nil {
		http.Error(w, "Ordner kann nicht angelegt werden", http.StatusBadRequest)
		return
	}
	writeJSON(w, map[string]bool{"ok": true})
}

// relocate verschiebt from nach to (beides absolut) und trägt die betroffenen Dateien ins Protokoll ein.
// Ein vorhandenes Ziel wird nie überschrieben.
func (s *Server) relocate(w http.ResponseWriter, r *http.Request, sh *share, fromAbs, fromRel, toAbs, toRel string) bool {
	info, err := os.Lstat(fromAbs)
	if err != nil {
		http.NotFound(w, r)
		return false
	}
	if other, err := os.Lstat(toAbs); err == nil && !os.SameFile(info, other) { // SameFile: nur Groß/Klein geändert
		http.Error(w, "Am Ziel gibt es das schon", http.StatusConflict)
		return false
	}
	if toRel == fromRel || strings.HasPrefix(toRel, fromRel+"/") {
		http.Error(w, "Ziel liegt in der Quelle", http.StatusBadRequest)
		return false
	}
	files, err := filesUnder(fromAbs, fromRel)
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return false
	}
	if err := os.MkdirAll(filepath.Dir(toAbs), 0o755); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return false
	}
	if err := os.Rename(fromAbs, toAbs); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return false
	}
	var last int64
	for _, old := range files {
		moved := toRel + strings.TrimPrefix(old, fromRel)
		if !strings.HasPrefix(old, trashDir+"/") {
			c, err := s.store.Record(r.Context(), sh.name, File{Path: old, Deleted: true})
			if err != nil {
				http.Error(w, "Datenbankfehler", http.StatusInternalServerError)
				return false
			}
			last = c.Seq
		}
		abs := filepath.Join(sh.root, filepath.FromSlash(moved))
		hash, size, err := hashFile(abs)
		if err != nil {
			continue
		}
		var mtime int64
		if st, err := os.Stat(abs); err == nil {
			mtime = st.ModTime().UnixNano()
		}
		c, err := s.store.Record(r.Context(), sh.name, File{Path: moved, Hash: hash, Size: size, MtimeNs: mtime})
		if err != nil {
			http.Error(w, "Datenbankfehler", http.StatusInternalServerError)
			return false
		}
		last = c.Seq
	}
	if last > 0 {
		s.hub.notify(sh.name, last)
	}
	return true
}

// move: POST /v1/shares/{id}/move {"from":"a","to":"b"} – umbenennen oder verschieben.
func (s *Server) move(w http.ResponseWriter, r *http.Request) {
	sh := s.shareFor(w, r)
	if sh == nil {
		return
	}
	var req struct{ From, To string }
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 16384)).Decode(&req) != nil {
		http.Error(w, "ungültige Anfrage", http.StatusBadRequest)
		return
	}
	from, fromAbs, err1 := sh.resolve(req.From)
	to, toAbs, err2 := sh.resolve(req.To)
	if err1 != nil || err2 != nil {
		http.Error(w, errBadPath.Error(), http.StatusBadRequest)
		return
	}
	if s.relocate(w, r, sh, fromAbs, from, toAbs, to) {
		writeJSON(w, map[string]bool{"ok": true})
	}
}

// restore: POST /v1/shares/{id}/restore {"trash":"<Zeitstempel>","path":"a"} – aus dem Papierkorb zurückholen.
func (s *Server) restore(w http.ResponseWriter, r *http.Request) {
	sh := s.shareFor(w, r)
	if sh == nil {
		return
	}
	var req struct{ Trash, Path string }
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 16384)).Decode(&req) != nil {
		http.Error(w, "ungültige Anfrage", http.StatusBadRequest)
		return
	}
	clean, abs, err := sh.resolve(req.Path)
	if err != nil || req.Trash == "" || strings.ContainsAny(req.Trash, "/\\") || strings.HasPrefix(req.Trash, "..") {
		http.Error(w, errBadPath.Error(), http.StatusBadRequest)
		return
	}
	trashRel := path.Join(trashDir, req.Trash, clean)
	fromAbs := filepath.Join(sh.root, filepath.FromSlash(trashRel))
	if !sh.inside(fromAbs) {
		http.Error(w, errBadPath.Error(), http.StatusBadRequest)
		return
	}
	if s.relocate(w, r, sh, fromAbs, trashRel, abs, clean) {
		writeJSON(w, map[string]bool{"ok": true})
	}
}
