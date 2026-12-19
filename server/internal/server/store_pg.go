package server

import (
	"context"
	"database/sql"
	"fmt"

	_ "github.com/jackc/pgx/v5/stdlib"
)

// PGStore speichert Geräte und Änderungsprotokoll in PostgreSQL.
type PGStore struct{ db *sql.DB }

const schema = `
CREATE TABLE IF NOT EXISTS devices (
  token_hash text PRIMARY KEY,
  name       text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS shares (
  name text PRIMARY KEY,
  seq  bigint NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS files (
  share    text NOT NULL,
  path     text NOT NULL,
  hash     text NOT NULL DEFAULT '',
  size     bigint NOT NULL DEFAULT 0,
  mtime_ns bigint NOT NULL DEFAULT 0,
  deleted  boolean NOT NULL DEFAULT false,
  seq      bigint NOT NULL,
  PRIMARY KEY (share, path)
);
CREATE INDEX IF NOT EXISTS files_share_seq ON files (share, seq);
`

// OpenPG öffnet die Datenbank und legt das Schema an. dsn z. B.
// "host=127.0.0.1 port=5432 user=... password=... dbname=... sslmode=disable".
func OpenPG(ctx context.Context, dsn string) (*PGStore, error) {
	db, err := sql.Open("pgx", dsn)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(10)
	if err := db.PingContext(ctx); err != nil {
		db.Close()
		return nil, err
	}
	if _, err := db.ExecContext(ctx, schema); err != nil {
		db.Close()
		return nil, fmt.Errorf("Schema anlegen: %w", err)
	}
	return &PGStore{db: db}, nil
}

func (p *PGStore) Register(ctx context.Context, device string) (string, error) {
	tok, h := newToken()
	_, err := p.db.ExecContext(ctx, `INSERT INTO devices(token_hash, name) VALUES($1, $2)`, h, device)
	return tok, err
}

func (p *PGStore) CheckToken(ctx context.Context, token string) (bool, error) {
	var one int
	err := p.db.QueryRowContext(ctx, `SELECT 1 FROM devices WHERE token_hash = $1`, hashToken(token)).Scan(&one)
	if err == sql.ErrNoRows {
		return false, nil
	}
	return err == nil, err
}

func (p *PGStore) Record(ctx context.Context, share string, f File) (Change, error) {
	tx, err := p.db.BeginTx(ctx, nil)
	if err != nil {
		return Change{}, err
	}
	defer tx.Rollback()
	if _, err := tx.ExecContext(ctx, `INSERT INTO shares(name) VALUES($1) ON CONFLICT DO NOTHING`, share); err != nil {
		return Change{}, err
	}
	var seq int64
	// Die Zeile wird gesperrt, damit die Nummern je Freigabe lückenlos und eindeutig bleiben.
	if err := tx.QueryRowContext(ctx, `UPDATE shares SET seq = seq + 1 WHERE name = $1 RETURNING seq`, share).Scan(&seq); err != nil {
		return Change{}, err
	}
	if _, err := tx.ExecContext(ctx, `
		INSERT INTO files(share, path, hash, size, mtime_ns, deleted, seq) VALUES($1,$2,$3,$4,$5,$6,$7)
		ON CONFLICT (share, path) DO UPDATE
		SET hash=$3, size=$4, mtime_ns=$5, deleted=$6, seq=$7`,
		share, f.Path, f.Hash, f.Size, f.MtimeNs, f.Deleted, seq); err != nil {
		return Change{}, err
	}
	if err := tx.Commit(); err != nil {
		return Change{}, err
	}
	return Change{Seq: seq, Path: f.Path, Hash: f.Hash, Size: f.Size, Deleted: f.Deleted}, nil
}

func (p *PGStore) Changes(ctx context.Context, share string, since int64) (int64, []Change, error) {
	var cur int64
	err := p.db.QueryRowContext(ctx, `SELECT seq FROM shares WHERE name = $1`, share).Scan(&cur)
	if err != nil && err != sql.ErrNoRows {
		return 0, nil, err
	}
	rows, err := p.db.QueryContext(ctx,
		`SELECT seq, path, hash, size, deleted FROM files WHERE share = $1 AND seq > $2 ORDER BY seq`, share, since)
	if err != nil {
		return 0, nil, err
	}
	defer rows.Close()
	out := []Change{}
	for rows.Next() {
		var c Change
		if err := rows.Scan(&c.Seq, &c.Path, &c.Hash, &c.Size, &c.Deleted); err != nil {
			return 0, nil, err
		}
		out = append(out, c)
	}
	return cur, out, rows.Err()
}

func (p *PGStore) Known(ctx context.Context, share string) (map[string]File, error) {
	rows, err := p.db.QueryContext(ctx,
		`SELECT path, hash, size, mtime_ns FROM files WHERE share = $1 AND NOT deleted`, share)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]File{}
	for rows.Next() {
		var f File
		if err := rows.Scan(&f.Path, &f.Hash, &f.Size, &f.MtimeNs); err != nil {
			return nil, err
		}
		out[f.Path] = f
	}
	return out, rows.Err()
}

func (p *PGStore) Ping(ctx context.Context) error { return p.db.PingContext(ctx) }
func (p *PGStore) Close() error                   { return p.db.Close() }
