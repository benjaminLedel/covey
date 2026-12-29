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

// The hard level needs an image for its proxy, and the deployment has one: its
// own, in the version that is running (#1011).
func TestDeploymentRunsItsOwnImageAsTheEgressProxy(t *testing.T) {
	raw, err := os.ReadFile("../../docker-compose.deploy.yml")
	if err != nil {
		t.Fatal(err)
	}
	if want := "\n    COVEY_EGRESS_PROXY_IMAGE: ${COVEY_EGRESS_PROXY_IMAGE:-${COVEY_IMAGE}}\n"; !strings.Contains(string(raw), want) {
		t.Errorf("docker-compose.deploy.yml is missing%s", want)
	}
}

// The same for how strongly egress is enforced (#1005): an operator who wrote
// "network" into the .env kept the cooperative level and was not told.
func TestComposeFilesPassTheEgressSettings(t *testing.T) {
	for _, file := range []string{"docker-compose.yml", "docker-compose.deploy.yml"} {
		raw, err := os.ReadFile("../../" + file)
		if err != nil {
			t.Fatal(err)
		}
		for _, line := range []string{
			"COVEY_EGRESS_ENFORCE: ${COVEY_EGRESS_ENFORCE:-true}",
			"COVEY_EGRESS_ISOLATION: ${COVEY_EGRESS_ISOLATION:-proxy}",
			"COVEY_EGRESS_ALLOW: ${COVEY_EGRESS_ALLOW:-}",
			"COVEY_OUTBOUND_ALLOW: ${COVEY_OUTBOUND_ALLOW:-}",
		} {
			if !strings.Contains(string(raw), "\n    "+line+"\n") {
				t.Errorf("%s does not pass on: %s", file, line)
			}
		}
	}
}
