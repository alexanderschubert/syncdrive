package server

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"
)

var fixedTime = time.Unix(1_700_000_000, 0)

func TestUnreadableEntriesAreSkippedNotDeleted(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("als root ist alles lesbar")
	}
	root := t.TempDir()
	os.MkdirAll(filepath.Join(root, "tresor"), 0o755)
	os.WriteFile(filepath.Join(root, "tresor", "a"), []byte("a"), 0o644)
	os.WriteFile(filepath.Join(root, ".vault"), []byte("v"), 0o644)
	os.WriteFile(filepath.Join(root, "frei.txt"), []byte("f"), 0o644)
	store := NewMemStore()
	cfg := Config{Invite: "x", Shares: map[string]string{"s": root}, Store: store}
	if _, err := New(cfg); err != nil {
		t.Fatal(err)
	}
	before, _, _ := store.Changes(context.Background(), "s", 0)

	// Rechte ändern sich: Ordner und Datei sind nicht mehr lesbar
	os.Chmod(filepath.Join(root, "tresor"), 0)
	os.Chmod(filepath.Join(root, ".vault"), 0)
	os.Chtimes(filepath.Join(root, ".vault"), fixedTime, fixedTime)
	t.Cleanup(func() { os.Chmod(filepath.Join(root, "tresor"), 0o755) })

	if _, err := New(cfg); err != nil {
		t.Fatalf("Start darf nicht scheitern: %v", err)
	}
	after, ch, _ := store.Changes(context.Background(), "s", before)
	if after != before || len(ch) != 0 {
		t.Fatalf("Unlesbares wurde eingetragen: %+v", ch)
	}
	// Ein frischer Server (leere Datenbank) startet ebenfalls
	if _, err := New(Config{Invite: "x", Shares: map[string]string{"s": root}}); err != nil {
		t.Fatal(err)
	}
}

func TestPutNeverOverwritesUnreadable(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("als root ist alles lesbar")
	}
	ts, tok, root := setup(t)
	os.Chmod(filepath.Join(root, "alt.txt"), 0)
	for _, match := range []string{"none", ""} {
		var r = do(t, "PUT", ts.URL+"/v1/shares/doku/files/alt.txt", tok, "neu", "If-Match", match)
		if r.StatusCode != 403 {
			t.Fatalf("If-Match %q: %d", match, r.StatusCode)
		}
	}
}
