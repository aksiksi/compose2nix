package main

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/compose-spec/compose-go/v2/loader"
)

func TestProjectNameFallback(t *testing.T) {
	t.Run("working directory", func(t *testing.T) {
		root := filepath.Join(t.TempDir(), "My Project")
		if err := os.Mkdir(root, 0o755); err != nil {
			t.Fatal(err)
		}
		composeFile := writeComposeFile(t, root, "services:\n  app:\n    image: alpine\n")
		g := Generator{
			Inputs:             []string{composeFile},
			RootPath:           root,
			GetWorkingDir:      &OsGetWd{},
			defaultProjectName: true,
		}
		config, err := g.Run(context.Background())
		if err != nil {
			t.Fatal(err)
		}
		if want := loader.NormalizeProjectName(filepath.Base(root)); config.Project.Name != want {
			t.Fatalf("project name = %q, want %q", config.Project.Name, want)
		}
	})

	t.Run("environment overrides Compose name", func(t *testing.T) {
		root := t.TempDir()
		composeFile := writeComposeFile(t, root, "name: from_compose\nservices:\n  app:\n    image: alpine\n")
		envFile := filepath.Join(root, "compose.env")
		if err := os.WriteFile(envFile, []byte("COMPOSE_PROJECT_NAME=from_env\n"), 0o600); err != nil {
			t.Fatal(err)
		}
		g := Generator{
			Inputs:             []string{composeFile},
			EnvFiles:           []string{envFile},
			RootPath:           root,
			GetWorkingDir:      &OsGetWd{},
			defaultProjectName: true,
		}
		config, err := g.Run(context.Background())
		if err != nil {
			t.Fatal(err)
		}
		if config.Project.Name != "from_env" {
			t.Fatalf("project name = %q, want %q", config.Project.Name, "from_env")
		}
	})

	t.Run("Compose name overrides directory", func(t *testing.T) {
		root := filepath.Join(t.TempDir(), "directory-name")
		if err := os.Mkdir(root, 0o755); err != nil {
			t.Fatal(err)
		}
		composeFile := writeComposeFile(t, root, "name: from_compose\nservices:\n  app:\n    image: alpine\n")
		g := Generator{
			Inputs:             []string{composeFile},
			RootPath:           root,
			GetWorkingDir:      &OsGetWd{},
			defaultProjectName: true,
		}
		config, err := g.Run(context.Background())
		if err != nil {
			t.Fatal(err)
		}
		if config.Project.Name != "from_compose" {
			t.Fatalf("project name = %q, want %q", config.Project.Name, "from_compose")
		}
	})
}

func writeComposeFile(t *testing.T, dir, contents string) string {
	t.Helper()
	filename := filepath.Join(dir, "compose.yml")
	if err := os.WriteFile(filename, []byte(contents), 0o600); err != nil {
		t.Fatal(err)
	}
	return filename
}
