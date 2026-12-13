package db

import (
	"context"
	"errors"
	"os"
	"strings"
	"testing"
	"testing/fstest"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

// Use a disposable PostgreSQL instance whose test user can create a role.
// The role has no login and only sees this test's schema via SET ROLE.
func TestMigrateUpRestrictedRole(t *testing.T) {
	url := os.Getenv("COVEY_TEST_MIGRATION_URL")
	if url == "" {
		t.Skip("set COVEY_TEST_MIGRATION_URL for the migration role integration test")
	}
	ctx := t.Context()
	cfg, err := pgxpool.ParseConfig(url)
	if err != nil {
		t.Fatal(err)
	}
	schema := "migration_" + strings.ReplaceAll(uuid.NewString(), "-", "")
	role := schema + "_app"
	cfg.ConnConfig.RuntimeParams["search_path"] = schema
	owner, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer owner.Close()
	exec := func(sql string) {
		t.Helper()
		if _, err := owner.Exec(ctx, sql); err != nil {
			t.Fatal(err)
		}
	}
	exec("CREATE ROLE " + role + " NOLOGIN")
	defer exec("DROP ROLE " + role)
	exec("CREATE SCHEMA " + schema)
	defer exec("DROP SCHEMA " + schema + " CASCADE")
	fsys := fstest.MapFS{"0001_first.up.sql": {Data: []byte("CREATE TABLE example (id integer)")}}
	if n, err := MigrateUp(ctx, owner, fsys); err != nil || n != 1 {
		t.Fatalf("bootstrap: %d, %v", n, err)
	}
	exec("GRANT USAGE ON SCHEMA " + schema + " TO " + role)
	exec("GRANT SELECT ON schema_migrations TO " + role)
	runtimeConfig := cfg.Copy()
	runtimeConfig.AfterConnect = func(ctx context.Context, conn *pgx.Conn) error {
		_, err := conn.Exec(ctx, "SET ROLE "+role)
		return err
	}
	runtime, err := pgxpool.NewWithConfig(ctx, runtimeConfig)
	if err != nil {
		t.Fatal(err)
	}
	defer runtime.Close()
	if n, err := MigrateUp(ctx, runtime, fsys); err != nil || n != 0 {
		t.Fatalf("current schema: %d, %v", n, err)
	}
	fsys["0002_second.up.sql"] = &fstest.MapFile{Data: []byte("CREATE TABLE next_example (id integer)")}
	n, err := MigrateUp(ctx, runtime, fsys)
	var pgErr *pgconn.PgError
	if n != 0 || !errors.As(err, &pgErr) || pgErr.Code != "42501" {
		t.Fatalf("pending migration must fail with insufficient privilege: %d, %v", n, err)
	}
	if n, err := MigrateUp(ctx, owner, fsys); err != nil || n != 1 {
		t.Fatalf("owner upgrade: %d, %v", n, err)
	}
	if n, err := MigrateUp(ctx, runtime, fsys); err != nil || n != 0 {
		t.Fatalf("after upgrade: %d, %v", n, err)
	}
}
