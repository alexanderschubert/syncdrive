package main

import (
	"context"
	"fmt"
	"log"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/alexanderschubert/syncdrive/server/internal/server"
)

func main() {
	addr := env("SD_ADDR", ":8080")
	invite := os.Getenv("SD_INVITE")
	if invite == "" {
		log.Fatal("SD_INVITE (Einladungscode) muss gesetzt sein")
	}
	shares := discoverShares()
	if len(shares) == 0 {
		log.Fatal("Keine Freigaben gefunden: SD_SHARES setzen oder Ordner unter " + env("SD_SHARES_DIR", "/shares") + " einbinden")
	}
	ctx := context.Background()
	store := openStore(ctx)
	defer store.Close()

	s, err := server.New(server.Config{Invite: invite, Shares: shares, Store: store})
	if err != nil {
		log.Fatal(err)
	}
	names := make([]string, 0, len(shares))
	for n := range shares {
		names = append(names, n)
	}
	sort.Strings(names)
	log.Printf("SyncDrive-Server auf %s, Freigaben: %s", addr, strings.Join(names, ", "))
	srv := &http.Server{Addr: addr, Handler: s.Handler(), ReadHeaderTimeout: 15 * time.Second}
	log.Fatal(srv.ListenAndServe())
}

// discoverShares: SD_SHARES="name=/pfad,name2=/pfad2" oder jeder Unterordner von SD_SHARES_DIR (Standard /shares).
func discoverShares() map[string]string {
	out := map[string]string{}
	for _, kv := range strings.Split(os.Getenv("SD_SHARES"), ",") {
		if name, dir, ok := strings.Cut(strings.TrimSpace(kv), "="); ok && name != "" {
			out[name] = dir
		}
	}
	if len(out) > 0 {
		return out
	}
	base := env("SD_SHARES_DIR", "/shares")
	entries, err := os.ReadDir(base)
	if err != nil {
		return out
	}
	for _, e := range entries {
		if e.IsDir() && !strings.HasPrefix(e.Name(), ".") {
			out[e.Name()] = filepath.Join(base, e.Name())
		}
	}
	return out
}

func openStore(ctx context.Context) server.Store {
	host := os.Getenv("DB_HOST")
	if host == "" {
		if os.Getenv("SD_STORE") == "memory" {
			log.Print("WARNUNG: Speicher-Ablage, nichts bleibt nach einem Neustart erhalten")
			return server.NewMemStore()
		}
		log.Fatal("DB_HOST fehlt (im Container setzt der Start die eingebaute Datenbank, sonst SD_STORE=memory nur zum Ausprobieren)")
	}
	u := url.URL{
		Scheme:   "postgres",
		User:     url.UserPassword(env("DB_USERNAME", "syncdrive"), os.Getenv("DB_PASSWORD")),
		Host:     host + ":" + env("DB_PORT", "5432"),
		Path:     env("DB_DATABASE", "syncdrive"),
		RawQuery: "sslmode=" + env("DB_SSLMODE", "prefer"),
	}
	var lastErr error
	for i := 1; i <= 30; i++ {
		st, err := server.OpenPG(ctx, u.String())
		if err == nil {
			return st
		}
		lastErr = err
		log.Printf("Warte auf die Datenbank (%d/30): %v", i, err)
		time.Sleep(2 * time.Second)
	}
	log.Fatal(fmt.Errorf("Datenbank nicht erreichbar: %w", lastErr))
	return nil
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}
