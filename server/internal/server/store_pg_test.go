package server

import (
	"context"
	"os"
	"testing"
)

// Läuft nur mit einer erreichbaren Datenbank: SD_TEST_PG="postgres://…" go test ./...
func TestPGStore(t *testing.T) {
	dsn := os.Getenv("SD_TEST_PG")
	if dsn == "" {
		t.Skip("SD_TEST_PG nicht gesetzt")
	}
	ctx := context.Background()
	st, err := OpenPG(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	share := "t-" + newTokenString()
	tok, err := st.Register(ctx, "mac")
	if err != nil {
		t.Fatal(err)
	}
	if ok, _ := st.CheckToken(ctx, tok); !ok {
		t.Fatal("Token gültig erwartet")
	}
	if ok, _ := st.CheckToken(ctx, "falsch"); ok {
		t.Fatal("falsches Token akzeptiert")
	}
	c1, _ := st.Record(ctx, share, File{Path: "a", Hash: "h1", Size: 1, MtimeNs: 5})
	c2, _ := st.Record(ctx, share, File{Path: "b", Hash: "h2", Size: 2})
	c3, _ := st.Record(ctx, share, File{Path: "a", Deleted: true})
	if c1.Seq != 1 || c2.Seq != 2 || c3.Seq != 3 {
		t.Fatalf("Nummern: %d %d %d", c1.Seq, c2.Seq, c3.Seq)
	}
	cur, ch, _ := st.Changes(ctx, share, 0)
	if cur != 3 || len(ch) != 2 || ch[0].Path != "b" || !ch[1].Deleted {
		t.Fatalf("Änderungen: %d %+v", cur, ch)
	}
	known, _ := st.Known(ctx, share)
	if len(known) != 1 || known["b"].Hash != "h2" {
		t.Fatalf("bekannt: %+v", known)
	}
}

func newTokenString() string { t, _ := newToken(); return t[:8] }
