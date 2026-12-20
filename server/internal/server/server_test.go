package server

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func setup(t *testing.T) (*httptest.Server, string, string) {
	t.Helper()
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "alt.txt"), []byte("alt"), 0o644); err != nil {
		t.Fatal(err)
	}
	s, err := New(Config{Invite: "geheim", Shares: map[string]string{"doku": root}})
	if err != nil {
		t.Fatal(err)
	}
	ts := httptest.NewServer(s.Handler())
	t.Cleanup(ts.Close)
	res, _ := http.Post(ts.URL+"/v1/devices", "application/json", strings.NewReader(`{"invite":"geheim","name":"mac"}`))
	var out struct{ Token string }
	json.NewDecoder(res.Body).Decode(&out)
	if out.Token == "" {
		t.Fatal("kein Token")
	}
	return ts, out.Token, root
}

func do(t *testing.T, method, url, tok, body string, hdr ...string) *http.Response {
	t.Helper()
	req, _ := http.NewRequest(method, url, strings.NewReader(body))
	if tok != "" {
		req.Header.Set("Authorization", "Bearer "+tok)
	}
	for i := 0; i+1 < len(hdr); i += 2 {
		req.Header.Set(hdr[i], hdr[i+1])
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	return res
}

func TestRegisterRejectsWrongInvite(t *testing.T) {
	ts, _, _ := setup(t)
	res, _ := http.Post(ts.URL+"/v1/devices", "application/json", strings.NewReader(`{"invite":"falsch"}`))
	if res.StatusCode != http.StatusForbidden {
		t.Fatalf("Status %d", res.StatusCode)
	}
}

func TestAuthRequired(t *testing.T) {
	ts, _, _ := setup(t)
	if res := do(t, "GET", ts.URL+"/v1/shares", "", ""); res.StatusCode != 401 {
		t.Fatalf("Status %d", res.StatusCode)
	}
}

func TestInitialScanAndChanges(t *testing.T) {
	ts, tok, _ := setup(t)
	res := do(t, "GET", ts.URL+"/v1/shares/doku/changes?since=0", tok, "")
	var out struct {
		Seq     int64
		Changes []Change
	}
	json.NewDecoder(res.Body).Decode(&out)
	if len(out.Changes) != 1 || out.Changes[0].Path != "alt.txt" {
		t.Fatalf("%+v", out)
	}
	if res := do(t, "PUT", ts.URL+"/v1/shares/doku/files/neu/a.txt", tok, "hallo"); res.StatusCode != 200 {
		t.Fatalf("PUT %d", res.StatusCode)
	}
	res = do(t, "GET", ts.URL+"/v1/shares/doku/changes?since="+itoa(out.Seq), tok, "")
	json.NewDecoder(res.Body).Decode(&out)
	if len(out.Changes) != 1 || out.Changes[0].Path != "neu/a.txt" {
		t.Fatalf("%+v", out)
	}
}

func itoa(n int64) string { b, _ := json.Marshal(n); return string(b) }

func TestPutIfMatchConflict(t *testing.T) {
	ts, tok, _ := setup(t)
	u := ts.URL + "/v1/shares/doku/files/alt.txt"
	if res := do(t, "PUT", u, tok, "x", "If-Match", "falscherhash"); res.StatusCode != 412 {
		t.Fatalf("Status %d", res.StatusCode)
	}
	if res := do(t, "PUT", u, tok, "x", "If-Match", "none"); res.StatusCode != 412 {
		t.Fatalf("Status %d", res.StatusCode)
	}
}

func TestPathTraversalRejected(t *testing.T) {
	ts, tok, root := setup(t)
	for _, p := range []string{"../x.txt", "a/../../x.txt", ".syncdrive-trash/x"} {
		res := do(t, "PUT", ts.URL+"/v1/shares/doku/files/"+p, tok, "böse")
		if res.StatusCode == 200 {
			t.Fatalf("%q wurde akzeptiert", p)
		}
	}
	if _, err := os.Stat(filepath.Join(filepath.Dir(root), "x.txt")); err == nil {
		t.Fatal("Datei außerhalb der Freigabe angelegt")
	}
}

func TestDeleteMovesToTrash(t *testing.T) {
	ts, tok, root := setup(t)
	if res := do(t, "DELETE", ts.URL+"/v1/shares/doku/files/alt.txt", tok, ""); res.StatusCode != 200 {
		t.Fatalf("Status %d", res.StatusCode)
	}
	if _, err := os.Stat(filepath.Join(root, "alt.txt")); err == nil {
		t.Fatal("Datei noch da")
	}
	found := false
	filepath.WalkDir(filepath.Join(root, trashDir), func(p string, d os.DirEntry, _ error) error {
		if d != nil && d.Name() == "alt.txt" {
			found = true
		}
		return nil
	})
	if !found {
		t.Fatal("nicht im Papierkorb")
	}
	res := do(t, "GET", ts.URL+"/v1/shares/doku/changes?since=0", tok, "")
	var out struct{ Changes []Change }
	json.NewDecoder(res.Body).Decode(&out)
	if len(out.Changes) != 1 || !out.Changes[0].Deleted {
		t.Fatalf("%+v", out)
	}
}

func TestReconcileAfterRestart(t *testing.T) {
	root := t.TempDir()
	os.WriteFile(filepath.Join(root, "bleibt.txt"), []byte("1"), 0o644)
	os.WriteFile(filepath.Join(root, "geht.txt"), []byte("2"), 0o644)
	store := NewMemStore()
	if _, err := New(Config{Invite: "x", Shares: map[string]string{"s": root}, Store: store}); err != nil {
		t.Fatal(err)
	}
	cur1, _, _ := store.Changes(context.Background(), "s", 0)
	// "Neustart": zwischenzeitlich wurde außerhalb der App eine Datei gelöscht und eine geändert/neu angelegt
	os.Remove(filepath.Join(root, "geht.txt"))
	os.WriteFile(filepath.Join(root, "neu.txt"), []byte("3"), 0o644)
	if _, err := New(Config{Invite: "x", Shares: map[string]string{"s": root}, Store: store}); err != nil {
		t.Fatal(err)
	}
	_, ch, _ := store.Changes(context.Background(), "s", cur1)
	got := map[string]bool{}
	for _, c := range ch {
		got[c.Path] = c.Deleted
	}
	if len(got) != 2 || got["neu.txt"] != false || got["geht.txt"] != true {
		t.Fatalf("unerwartet: %+v", got)
	}
	if _, ok := got["bleibt.txt"]; ok {
		t.Fatal("unveränderte Datei wurde neu eingetragen")
	}
}

func TestHealthz(t *testing.T) {
	ts, _, _ := setup(t)
	res, err := http.Get(ts.URL + "/healthz")
	if err != nil || res.StatusCode != 200 {
		t.Fatalf("healthz: %v %v", err, res)
	}
}

func TestEventsPushOnUpload(t *testing.T) {
	ts, tok, _ := setup(t)
	req, _ := http.NewRequest("GET", ts.URL+"/v1/shares/doku/events", nil)
	req.Header.Set("Authorization", "Bearer "+tok)
	res, err := http.DefaultClient.Do(req)
	if err != nil || res.StatusCode != 200 {
		t.Fatalf("events: %v %v", err, res)
	}
	defer res.Body.Close()
	lines := make(chan string, 8)
	go func() {
		buf := make([]byte, 256)
		for {
			n, err := res.Body.Read(buf)
			if n > 0 {
				lines <- string(buf[:n])
			}
			if err != nil {
				return
			}
		}
	}()
	first := <-lines
	if !strings.Contains(first, `"seq":1`) { // alt.txt aus setup()
		t.Fatalf("Startstand: %q", first)
	}
	if r := do(t, "PUT", ts.URL+"/v1/shares/doku/files/neu.txt", tok, "x"); r.StatusCode != 200 {
		t.Fatalf("PUT %d", r.StatusCode)
	}
	select {
	case got := <-lines:
		if !strings.Contains(got, `"seq":2`) {
			t.Fatalf("Ereignis: %q", got)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("kein Ereignis nach dem Hochladen")
	}
}

func TestEventsRequireAuth(t *testing.T) {
	ts, _, _ := setup(t)
	if r := do(t, "GET", ts.URL+"/v1/shares/doku/events", "", ""); r.StatusCode != 401 {
		t.Fatalf("Status %d", r.StatusCode)
	}
}
