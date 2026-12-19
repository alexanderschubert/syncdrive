package main

import (
	"log"
	"net/http"
	"os"
	"strings"

	"github.com/alexanderschubert/syncdrive/server/internal/server"
)

func main() {
	addr := env("SD_ADDR", ":8080")
	invite := os.Getenv("SD_INVITE")
	if invite == "" {
		log.Fatal("SD_INVITE (Einladungscode) muss gesetzt sein")
	}
	shares := map[string]string{}
	// SD_SHARES="dokumente=/shares/dokumente,fotos=/shares/fotos"
	for _, kv := range strings.Split(os.Getenv("SD_SHARES"), ",") {
		if name, dir, ok := strings.Cut(strings.TrimSpace(kv), "="); ok {
			shares[name] = dir
		}
	}
	if len(shares) == 0 {
		log.Fatal("SD_SHARES ist leer")
	}
	s, err := server.New(server.Config{Invite: invite, Shares: shares})
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("SyncDrive-Server auf %s, %d Freigabe(n)", addr, len(shares))
	log.Fatal(http.ListenAndServe(addr, s.Handler()))
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}
