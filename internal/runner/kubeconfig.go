//go:build kubernetes

package runner

import (
	"errors"
	"fmt"
	"net/netip"
	"regexp"

	"k8s.io/apimachinery/pkg/api/resource"
	"k8s.io/apimachinery/pkg/util/validation"
)

type kubeSettings struct {
	ns, runtimeClass, storageClass, pullSecret string
	dnsServer, clusterDomain, proxyService     string
	homeSize                                   resource.Quantity
}

var pinnedImage = regexp.MustCompile(`^[^@[:space:]]+@sha256:[0-9a-f]{64}$`)

func readKubeSettings(get func(string) string) (kubeSettings, error) {
	var s kubeSettings
	for _, field := range []struct {
		key, fallback string
		dest          *string
		validate      func(string) []string
	}{
		{"COVEY_SANDBOX_NAMESPACE", "covey-sandboxes", &s.ns, validation.IsDNS1123Label},
		{"COVEY_RUNTIME_CLASS", "gvisor", &s.runtimeClass, validation.IsDNS1123Subdomain},
		{"COVEY_STORAGE_CLASS", "", &s.storageClass, validation.IsDNS1123Subdomain},
		{"COVEY_CLUSTER_DOMAIN", "cluster.local", &s.clusterDomain, validation.IsDNS1123Subdomain},
		{"COVEY_PROXY_SERVICE", "covey-runner.covey", &s.proxyService, validation.IsDNS1123Subdomain},
	} {
		value := get(field.key)
		if value == "" {
			value = field.fallback
		}
		if len(field.validate(value)) != 0 {
			return s, fmt.Errorf("invalid or missing %s", field.key)
		}
		*field.dest = value
	}
	s.pullSecret = get("COVEY_PULL_SECRET")
	if s.pullSecret != "" && len(validation.IsDNS1123Subdomain(s.pullSecret)) != 0 {
		return s, errors.New("invalid COVEY_PULL_SECRET")
	}
	s.dnsServer = get("COVEY_CLUSTER_DNS")
	if a, err := netip.ParseAddr(s.dnsServer); err != nil || a.Zone() != "" || !a.IsGlobalUnicast() {
		return s, errors.New("COVEY_CLUSTER_DNS must be the cluster DNS service IP")
	}
	size := get("COVEY_HOME_SIZE")
	if size == "" {
		size = "32Gi"
	}
	q, err := resource.ParseQuantity(size)
	if err != nil || q.Sign() <= 0 {
		return s, errors.New("COVEY_HOME_SIZE must be a positive storage quantity")
	}
	s.homeSize = q
	return s, nil
}
