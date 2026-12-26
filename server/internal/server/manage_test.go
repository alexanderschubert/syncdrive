package server

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"testing"
)

func decode[T any](t *testing.T, res *http.Response) (v T) {
	t.Helper()
	if err := json.NewDecoder(res.Body).Decode(&v); err != nil {
		t.Fatal(err)
	}
	return v
}

type listing struct{ Entries []Entry }
type changeList struct{ Changes []Change }

func names(l listing) (out []string) {
	for _, e := range l.Entries {
		out = append(out, e.Name)
	}
	return
}

// state: Pfad -> gelöscht?
func state(t *testing.T, base, tok string) map[string]bool {
	m := map[string]bool{}
	for _, c := range decode[changeList](t, do(t, "GET", base+"/changes?since=0", tok, "")).Changes {
		m[c.Path] = c.Deleted
	}
	return m
}

func TestManageFolderMoveDeleteRestore(t *testing.T) {
	ts, tok, root := setup(t)
	base := ts.URL + "/v1/shares/doku"

	if r := do(t, "POST", base+"/folders/Ordner", tok, ""); r.StatusCode != 200 {
		t.Fatalf("mkdir %d", r.StatusCode)
	}
	if r := do(t, "POST", base+"/folders/Ordner", tok, ""); r.StatusCode != 409 {
		t.Fatalf("doppelter Ordner %d", r.StatusCode)
	}
	l := decode[listing](t, do(t, "GET", base+"/list", tok, ""))
	if n := names(l); len(n) != 2 || n[0] != "Ordner" || n[1] != "alt.txt" || !l.Entries[0].Dir {
		t.Fatalf("Liste: %+v", l)
	}

	if r := do(t, "POST", base+"/move", tok, `{"from":"alt.txt","to":"Ordner/neu.txt"}`); r.StatusCode != 200 {
		t.Fatalf("move %d", r.StatusCode)
	}
	if m := state(t, base, tok); !m["alt.txt"] || m["Ordner/neu.txt"] {
		t.Fatalf("nach Verschieben: %+v", m)
	}

	// Ordner umbenennen: alle Dateien darin ziehen im Protokoll mit um
	if r := do(t, "POST", base+"/move", tok, `{"from":"Ordner","to":"Akten"}`); r.StatusCode != 200 {
		t.Fatalf("move dir %d", r.StatusCode)
	}
	if m := state(t, base, tok); !m["Ordner/neu.txt"] || m["Akten/neu.txt"] {
		t.Fatalf("nach Umbenennen: %+v", m)
	}

	// Ordner löschen: jede Datei darin gilt als gelöscht
	res := do(t, "DELETE", base+"/files/Akten", tok, "")
	del := decode[struct{ Trash string }](t, res)
	if res.StatusCode != 200 || del.Trash == "" {
		t.Fatalf("delete %d %+v", res.StatusCode, del)
	}
	if m := state(t, base, tok); !m["Akten/neu.txt"] {
		t.Fatalf("Löschen nicht vermerkt: %+v", m)
	}

	if r := do(t, "POST", base+"/restore", tok, `{"trash":"`+del.Trash+`","path":"Akten"}`); r.StatusCode != 200 {
		t.Fatalf("restore %d", r.StatusCode)
	}
	if _, err := os.Stat(filepath.Join(root, "Akten", "neu.txt")); err != nil {
		t.Fatal("nicht wiederhergestellt")
	}
	m := state(t, base, tok)
	if m["Akten/neu.txt"] {
		t.Fatalf("nach Wiederherstellen: %+v", m)
	}
	for p := range m {
		if filepath.HasPrefix(p, trashDir) {
			t.Fatalf("Papierkorb-Pfad im Protokoll: %s", p)
		}
	}
}

func TestManageNeverOverwritesOrEscapes(t *testing.T) {
	ts, tok, root := setup(t)
	base := ts.URL + "/v1/shares/doku"
	do(t, "PUT", base+"/files/b.txt", tok, "b")
	if r := do(t, "POST", base+"/move", tok, `{"from":"alt.txt","to":"b.txt"}`); r.StatusCode != 409 {
		t.Fatalf("überschrieben? %d", r.StatusCode)
	}
	for _, body := range []string{`{"from":"alt.txt","to":"../x"}`, `{"from":"../x","to":"y"}`, `{"from":"alt.txt","to":".syncdrive-trash/x"}`} {
		if r := do(t, "POST", base+"/move", tok, body); r.StatusCode != 400 {
			t.Fatalf("%s -> %d", body, r.StatusCode)
		}
	}
	outside := t.TempDir()
	os.WriteFile(filepath.Join(outside, "geheim"), []byte("x"), 0o644)
	if err := os.Symlink(outside, filepath.Join(root, "raus")); err != nil {
		t.Skip("keine Symlinks")
	}
	for _, u := range []string{"/list?path=raus", "/files/raus/geheim"} {
		if r := do(t, "GET", base+u, tok, ""); r.StatusCode == 200 {
			t.Fatalf("%s führt aus der Freigabe", u)
		}
	}
	if r := do(t, "PUT", base+"/files/raus/neu", tok, "x"); r.StatusCode == 200 {
		t.Fatal("Schreiben über Link nach außen")
	}
	for _, n := range names(decode[listing](t, do(t, "GET", base+"/list", tok, ""))) {
		if n == "raus" {
			t.Fatal("Link wird gelistet")
		}
	}
}
