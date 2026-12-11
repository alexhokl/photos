package cmd

import (
	"testing"
)

func TestResolveEditor(t *testing.T) {
	tests := []struct {
		name    string
		editor  string
		want    string
		wantErr bool
	}{
		{"bare name", "nvim", "nvim", false},
		{"absolute path", "/opt/homebrew/bin/nvim", "nvim", false},
		{"debian alternative", "/usr/bin/editor", "editor", false},
		{"unset", "", "", true},
		{"unsupported program", "/tmp/evil", "", true},
		{"shell command", "vim; rm -rf ~", "", true},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, err := resolveEditor(tt.editor)
			if (err != nil) != tt.wantErr {
				t.Fatalf("resolveEditor(%q) error = %v, wantErr %v", tt.editor, err, tt.wantErr)
			}
			if got != tt.want {
				t.Errorf("resolveEditor(%q) = %q, want %q", tt.editor, got, tt.want)
			}
		})
	}
}
