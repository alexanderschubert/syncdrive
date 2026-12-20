package server

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"sync"
)

// File ist der zuletzt bekannte Zustand einer Datei in einer Freigabe.
type File struct {
	Path    string
	Hash    string
	Size    int64
	MtimeNs int64
	Deleted bool
}

// Change ist ein Eintrag im Änderungsprotokoll einer Freigabe.
type Change struct {
	Seq     int64  `json:"seq"`
	Path    string `json:"path"`
	Hash    string `json:"hash,omitempty"`
	Size    int64  `json:"size,omitempty"`
	Deleted bool   `json:"deleted,omitempty"`
}

// Store hält Geräte-Tokens und das Änderungsprotokoll. Es gibt eine Implementierung
// im Speicher (Tests, Entwicklung) und eine mit PostgreSQL.
type Store interface {
	Register(ctx context.Context, device string) (token string, err error)
	CheckToken(ctx context.Context, token string) (bool, error)
	// Record trägt eine Änderung ein und vergibt die nächste Nummer der Freigabe.
	Record(ctx context.Context, share string, f File) (Change, error)
	// Changes liefert je Pfad den letzten Eintrag mit Nummer > since sowie die aktuelle Nummer.
	Changes(ctx context.Context, share string, since int64) (cur int64, out []Change, err error)
	// Known liefert die zuletzt bekannten, nicht gelöschten Dateien.
	Known(ctx context.Context, share string) (map[string]File, error)
	Ping(ctx context.Context) error
	Close() error
}

func newToken() (token, hash string) {
	b := make([]byte, 32)
	_, _ = rand.Read(b)
	token = hex.EncodeToString(b)
	return token, hashToken(token)
}

func hashToken(t string) string {
	h := sha256.Sum256([]byte(t))
	return hex.EncodeToString(h[:])
}

// ---- Speicher-Implementierung ----

type memShare struct {
	seq   int64
	files map[string]memEntry
}
type memEntry struct {
	File
	Seq int64
}

type MemStore struct {
	mu     sync.Mutex
	tokens map[string]string
	shares map[string]*memShare
}

func NewMemStore() *MemStore {
	return &MemStore{tokens: map[string]string{}, shares: map[string]*memShare{}}
}

func (m *MemStore) Register(_ context.Context, device string) (string, error) {
	tok, h := newToken()
	m.mu.Lock()
	m.tokens[h] = device
	m.mu.Unlock()
	return tok, nil
}

func (m *MemStore) CheckToken(_ context.Context, token string) (bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	_, ok := m.tokens[hashToken(token)]
	return ok, nil
}

func (m *MemStore) share(name string) *memShare {
	s := m.shares[name]
	if s == nil {
		s = &memShare{files: map[string]memEntry{}}
		m.shares[name] = s
	}
	return s
}

func (m *MemStore) Record(_ context.Context, share string, f File) (Change, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	s := m.share(share)
	s.seq++
	s.files[f.Path] = memEntry{File: f, Seq: s.seq}
	return Change{Seq: s.seq, Path: f.Path, Hash: f.Hash, Size: f.Size, Deleted: f.Deleted}, nil
}

func (m *MemStore) Changes(_ context.Context, share string, since int64) (int64, []Change, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	s := m.share(share)
	out := []Change{}
	for _, e := range s.files {
		if e.Seq > since {
			out = append(out, Change{Seq: e.Seq, Path: e.Path, Hash: e.Hash, Size: e.Size, Deleted: e.Deleted})
		}
	}
	return s.seq, out, nil
}

func (m *MemStore) Known(_ context.Context, share string) (map[string]File, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := map[string]File{}
	for p, e := range m.share(share).files {
		if !e.Deleted {
			out[p] = e.File
		}
	}
	return out, nil
}

func (m *MemStore) Ping(context.Context) error { return nil }
func (m *MemStore) Close() error               { return nil }
