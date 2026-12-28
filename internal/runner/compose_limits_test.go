package runner

import (
	"os"
	"strings"
	"testing"
)

// The Compose file hands variables to the container one by one, so a setting
// it does not name is accepted in the .env and has no effect (#990).
func TestComposeDeploymentPassesTheSandboxLimits(t *testing.T) {
	raw, err := os.ReadFile("../../docker-compose.deploy.yml")
	if err != nil {
		t.Fatal(err)
	}
	for _, line := range []string{
		"COVEY_SANDBOX_MEMORY: ${COVEY_SANDBOX_MEMORY-8g}",
		"COVEY_SANDBOX_CPUS: ${COVEY_SANDBOX_CPUS:-}",
		"COVEY_SANDBOX_CPU_SHARES: ${COVEY_SANDBOX_CPU_SHARES:-}",
	} {
		if !strings.Contains(string(raw), "\n    "+line+"\n") {
			t.Errorf("docker-compose.deploy.yml does not pass on: %s", line)
		}
	}
	if err := CheckMemoryLimit("8g"); err != nil {
		t.Error(err)
	}
}
