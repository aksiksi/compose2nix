package main

import "testing"

func TestHealthCheckMissingCommand(t *testing.T) {
	for _, kind := range []string{"CMD", "CMD-SHELL"} {
		if _, err := healthCheckCommandToString([]string{kind}); err == nil {
			t.Errorf("expected an error for %s without a command", kind)
		}
	}
}
