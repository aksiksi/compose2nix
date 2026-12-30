package main

import (
	"testing"

	"github.com/compose-spec/compose-go/v2/types"
	"github.com/google/go-cmp/cmp"
)

func TestPortConfigsToPortStrings(t *testing.T) {
	ports := []types.ServicePortConfig{
		{HostIP: "::1", Published: "8080", Target: 80, Protocol: "tcp"},
		{HostIP: "127.0.0.1", Target: 81},
		{Target: 53, Protocol: "udp"},
	}
	want := []string{"[::1]:8080:80/tcp", "127.0.0.1::81", "53/udp"}
	if diff := cmp.Diff(want, portConfigsToPortStrings(ports)); diff != "" {
		t.Errorf("port mappings (-want +got):\n%s", diff)
	}
}
