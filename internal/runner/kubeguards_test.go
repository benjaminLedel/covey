//go:build kubernetes

package runner

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	v1 "k8s.io/api/core/v1"
	netv1 "k8s.io/api/networking/v1"
	meta "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/watch"
	ktest "k8s.io/client-go/testing"
)

func TestKubeIsolationBaseline(t *testing.T) {
	k, c := kubeFixture()
	ctx := t.Context()
	policies := c.NetworkingV1().NetworkPolicies(k.ns)
	if k.checkIsolation(ctx) == nil {
		t.Fatal("missing policy")
	}
	baseline := &netv1.NetworkPolicy{ObjectMeta: meta.ObjectMeta{Name: "default-deny"}, Spec: netv1.NetworkPolicySpec{PolicyTypes: []netv1.PolicyType{netv1.PolicyTypeIngress, netv1.PolicyTypeEgress}}}
	if _, err := policies.Create(ctx, baseline, meta.CreateOptions{}); err != nil {
		t.Fatal(err)
	}
	if err := k.checkIsolation(ctx); err != nil {
		t.Fatal(err)
	}
	for _, change := range []func(*netv1.NetworkPolicySpec){
		func(p *netv1.NetworkPolicySpec) { p.PolicyTypes = p.PolicyTypes[:1] },
		func(p *netv1.NetworkPolicySpec) { p.PodSelector.MatchLabels = map[string]string{"app": "other"} },
		func(p *netv1.NetworkPolicySpec) { p.Egress = []netv1.NetworkPolicyEgressRule{{}} },
		func(p *netv1.NetworkPolicySpec) { p.Ingress = []netv1.NetworkPolicyIngressRule{{}} },
	} {
		bad := baseline.DeepCopy()
		change(&bad.Spec)
		if _, err := policies.Update(ctx, bad, meta.UpdateOptions{}); err != nil {
			t.Fatal(err)
		}
		if k.checkIsolation(ctx) == nil {
			t.Fatalf("invalid policy accepted: %+v", bad.Spec)
		}
	}
}

func TestKubeServiceCannotInitiate(t *testing.T) {
	k, c := kubeFixture()
	id := uuid.New()
	p := k.sandboxPod(StartSandbox{AgentID: id}, nil, "")
	if err := k.serviceNetwork(t.Context(), p, id); err != nil {
		t.Fatal(err)
	}
	policy, err := c.NetworkingV1().NetworkPolicies(k.ns).Get(t.Context(), p.Name+"-in", meta.GetOptions{})
	if err != nil {
		t.Fatal(err)
	}
	s := policy.Spec
	if s.PodSelector.MatchLabels[roleKey] != "service" || len(s.PolicyTypes) != 2 || s.PolicyTypes[1] != netv1.PolicyTypeEgress || len(s.Egress) != 0 || len(s.Ingress) != 1 {
		t.Fatal("service egress is not isolated")
	}
}

func TestKubeScopedCredentials(t *testing.T) {
	k, c := kubeFixture()
	id := uuid.New()
	p := k.sandboxPod(StartSandbox{AgentID: id, EgressToken: "proxy-token", Env: map[string]string{"COVEY_DAEMON_TOKEN": "daemon-$(literal)"}}, nil, "")
	p.UID = "test-owner"
	pod, err := k.createWithEnv(t.Context(), p)
	if err != nil {
		t.Fatal(err)
	}
	stored, err := json.Marshal(pod)
	if err != nil || bytes.Contains(stored, []byte("proxy-token")) || bytes.Contains(stored, []byte("daemon-")) {
		t.Fatal("credential in Pod")
	}
	secrets, err := c.CoreV1().Secrets(k.ns).List(t.Context(), meta.ListOptions{})
	if err != nil || len(secrets.Items) != 1 {
		t.Fatal("expected one Secret", err)
	}
	secret := secrets.Items[0]
	if secret.OwnerReferences[0].UID != pod.UID || !*secret.Immutable || !strings.HasPrefix(secret.Name, p.Name+"-env-") {
		t.Fatal("wrong Secret owner")
	}
	for _, env := range pod.Spec.Containers[1].Env {
		ref := env.ValueFrom.SecretKeyRef
		if ref.Name != secret.Name || env.Value != "" {
			t.Fatal("expected Secret reference")
		}
		if env.Name == "COVEY_DAEMON_TOKEN" && string(secret.Data[ref.Key]) != "daemon-$(literal)" {
			t.Fatal("changed literal")
		}
	}
}

func TestKubeWaitCancellation(t *testing.T) {
	k, c := kubeFixture()
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	p := k.pod(uuid.New(), "agent")
	if _, err := c.CoreV1().Pods(k.ns).Create(ctx, p, meta.CreateOptions{}); err != nil {
		t.Fatal(err)
	}
	c.PrependWatchReactor("pods", func(ktest.Action) (bool, watch.Interface, error) {
		cancel()
		return true, watch.NewRaceFreeFake(), nil
	})
	done := make(chan string, 1)
	go func() { done <- k.Wait(ctx, p.Name) }()
	select {
	case msg := <-done:
		if msg != "context canceled" {
			t.Fatal(msg)
		}
	case <-time.After(time.Second):
		t.Fatal("watch ignored cancellation")
	}
}

func TestKubeSecretFailureRollsBack(t *testing.T) {
	k, c := kubeFixture()
	c.PrependReactor("create", "secrets", func(ktest.Action) (bool, runtime.Object, error) { return true, nil, io.ErrUnexpectedEOF })
	p := k.sandboxPod(StartSandbox{AgentID: uuid.New()}, nil, "")
	if _, err := k.createWithEnv(t.Context(), p); err == nil {
		t.Fatal("missing Secret accepted")
	}
	pods, err := c.CoreV1().Pods(k.ns).List(t.Context(), meta.ListOptions{})
	if err != nil || len(pods.Items) != 0 {
		t.Fatal("orphaned Pod", err)
	}
}

type recordingLink struct {
	Transport
	sent []Message
}

func (r *recordingLink) Send(_ context.Context, m Message) error {
	r.sent = append(r.sent, m)
	return nil
}

func TestKubeSyncBrokenStream(t *testing.T) {
	k, _ := kubeFixture()
	id := uuid.New()
	reply, err := encode(TypeHomeSynced, "", HomeSynced{AgentID: id})
	if err != nil {
		t.Fatal(err)
	}
	var stream bytes.Buffer
	if err := json.NewEncoder(&stream).Encode(frame{Msg: &reply}); err != nil {
		t.Fatal(err)
	}
	link := &recordingLink{}
	err = exchangeHome(t.Context(), k.node, link, "sync", homeRequest{Agent: id, Sync: &SyncHome{AgentID: id}}, &stream, io.Discard)
	if err == nil || len(link.sent) != 0 {
		t.Fatal("premature success before helper finished")
	}
}

type slowTransfer struct {
	sandboxProvider
	started chan struct{}
}

func (s slowTransfer) remoteHome(ctx context.Context, _ *Node, _ Transport, _ string, _ homeRequest) error {
	close(s.started)
	<-ctx.Done()
	return ctx.Err()
}
func TestKubeTransferYieldsToLifecycle(t *testing.T) {
	for _, operation := range []string{TypeStopSandbox, TypeAddServices} {
		t.Run(operation, func(t *testing.T) { testTransferPreemption(t, operation) })
	}
}

func testTransferPreemption(t *testing.T, operation string) {
	k, _ := kubeFixture()
	transfer := slowTransfer{started: make(chan struct{})}
	k.node.provider = transfer
	id := uuid.New()
	msg, _ := encode(TypeHomeOp, "download", HomeOp{AgentID: id})
	k.node.handle(t.Context(), &recordingLink{}, msg)
	select {
	case <-transfer.started:
	case <-time.After(time.Second):
		t.Fatal("transfer never started")
	}
	var request any = StopSandbox{AgentID: id}
	if operation == TypeAddServices {
		request = AddServices{AgentID: id}
	}
	next, _ := encode(operation, "next", request)
	k.node.handle(t.Context(), &recordingLink{}, next)
	done := make(chan struct{})
	k.node.inOrder(id, func() { close(done) })
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("lifecycle request blocked by transfer")
	}
}

func TestKubeWaitOnlyForOwnMissingEnvSecret(t *testing.T) {
	k, client := kubeFixture()
	p, err := k.createWithEnv(t.Context(), k.sandboxPod(StartSandbox{AgentID: uuid.New()}, nil, ""))
	if err != nil {
		t.Fatal(err)
	}
	secret := p.Spec.Containers[1].Env[0].ValueFrom.SecretKeyRef.Name
	missing := "secret \"" + secret + "\" not found"
	if !waitingForEnvSecret(p, "agent", missing) || waitingForEnvSecret(p, "home", missing) {
		t.Fatal("retry must be scoped to the referencing container")
	}
	for _, msg := range []string{
		"couldn't find key c1-0 in Secret covey-sandboxes/" + secret,
		"secret \"other-env-123\" not found", "secret \"" + p.Name + "-env-old\" not found",
		missing + " (unexpected)", "permission denied for " + secret,
	} {
		if waitingForEnvSecret(p, "agent", msg) {
			t.Errorf("unexpected retry for %q", msg)
		}
	}
	p.Status.ContainerStatuses = []v1.ContainerStatus{{Name: "agent", State: v1.ContainerState{Waiting: &v1.ContainerStateWaiting{
		Reason: "CreateContainerConfigError", Message: "couldn't find key c1-0 in Secret covey-sandboxes/" + secret,
	}}}}
	if _, err := client.CoreV1().Pods(k.ns).UpdateStatus(t.Context(), p, meta.UpdateOptions{}); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), time.Second)
	defer cancel()
	if _, err := k.await(ctx, p, "agent"); err == nil || err.Error() != "CreateContainerConfigError" {
		t.Fatalf("key mismatch did not fail promptly: %v", err)
	}
}
