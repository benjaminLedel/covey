//go:build kubernetes

package runner

import (
	"archive/tar"
	"context"
	"covey/internal/sandbox"
	"errors"
	"fmt"
	"github.com/google/uuid"
	"io"
	v1 "k8s.io/api/core/v1"
	netv1 "k8s.io/api/networking/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/resource"
	meta "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/fields"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/apimachinery/pkg/watch"
	core "k8s.io/client-go/kubernetes/typed/core/v1"
	network "k8s.io/client-go/kubernetes/typed/networking/v1"
	"k8s.io/client-go/rest"
	"k8s.io/utils/ptr"
	"maps"
	"os"
	"slices"
	"strings"
	"time"
)

const (
	runnerKey = "covey.work/runner"
	agentKey  = "covey.work/agent"
	roleKey   = "covey.work/role"
)

type Kubernetes struct {
	stats  kubeStats
	config *rest.Config
	core   core.CoreV1Interface
	net    network.NetworkingV1Interface
	kubeSettings
	runner, helper string
	node           *Node
	engine         *Docker
}

func NewKubernetesNode(ctx context.Context, n *Node, helper string) error {
	if !pinnedImage.MatchString(helper) {
		return errors.New("COVEY_HELPER_IMAGE must be digest pinned")
	}
	for _, image := range n.Images {
		if !pinnedImage.MatchString(image) {
			return errors.New("Kubernetes sandbox images must be digest pinned")
		}
	}
	settings, err := readKubeSettings(os.Getenv)
	if err != nil {
		return err
	}
	cfg, e := rest.InClusterConfig()
	if e != nil {
		return e
	}
	c, e := core.NewForConfig(cfg)
	if e != nil {
		return e
	}
	nw, e := network.NewForConfig(cfg)
	if e != nil {
		return e
	}
	k := &Kubernetes{kubeSettings: settings, config: cfg, core: c, net: nw, runner: n.RunnerID.String(), helper: helper, node: n, engine: n.Docker}
	if err := k.checkIsolation(ctx); err != nil {
		return err
	}
	n.provider = k
	n.Packaged = true
	n.Docker = nil
	return nil
}

// Check the operator-owned baseline before accepting work. Additional rules
// are additive. Only cluster tests can prove effective CNI and DNS enforcement.
func (k *Kubernetes) checkIsolation(ctx context.Context) error {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	policy, err := k.net.NetworkPolicies(k.ns).Get(ctx, "default-deny", meta.GetOptions{})
	if err != nil {
		return fmt.Errorf("sandbox namespace %q requires default-deny: %w", k.ns, err)
	}
	spec := policy.Spec
	if policy.DeletionTimestamp != nil || len(spec.PodSelector.MatchLabels)+len(spec.PodSelector.MatchExpressions) != 0 ||
		len(spec.Ingress)+len(spec.Egress) != 0 || !slices.Contains(spec.PolicyTypes, netv1.PolicyTypeIngress) || !slices.Contains(spec.PolicyTypes, netv1.PolicyTypeEgress) {
		return fmt.Errorf("default-deny must deny ingress and egress for every Pod in %q", k.ns)
	}
	return nil
}

func (k *Kubernetes) workDir() string { return k.engine.DataDir }
func agentName(id uuid.UUID) string   { return "a-" + id.String() }
func (k *Kubernetes) labels(id uuid.UUID, role string) map[string]string {
	return map[string]string{runnerKey: k.runner, agentKey: id.String(), roleKey: role}
}
func (k *Kubernetes) pod(id uuid.UUID, role string) *v1.Pod {
	p := &v1.Pod{ObjectMeta: meta.ObjectMeta{Name: agentName(id), Namespace: k.ns, Labels: k.labels(id, role)}, Spec: v1.PodSpec{
		RuntimeClassName: ptr.To(k.runtimeClass), RestartPolicy: v1.RestartPolicyNever, AutomountServiceAccountToken: ptr.To(false), EnableServiceLinks: ptr.To(false),

		SecurityContext: &v1.PodSecurityContext{RunAsNonRoot: ptr.To(true), RunAsUser: ptr.To(int64(1001)), RunAsGroup: ptr.To(int64(1001)), FSGroup: ptr.To(int64(1001)), SeccompProfile: &v1.SeccompProfile{Type: v1.SeccompProfileTypeRuntimeDefault}},
	}}
	if k.pullSecret != "" {
		p.Spec.ImagePullSecrets = []v1.LocalObjectReference{{Name: k.pullSecret}}
	}
	return p
}
func containerSpec(name, image string) v1.Container {
	return v1.Container{Name: name, Image: image, ImagePullPolicy: v1.PullIfNotPresent,
		SecurityContext: &v1.SecurityContext{AllowPrivilegeEscalation: ptr.To(false), Capabilities: &v1.Capabilities{Drop: []v1.Capability{"ALL"}}},
		Resources:       v1.ResourceRequirements{Requests: v1.ResourceList{v1.ResourceCPU: resource.MustParse("100m"), v1.ResourceMemory: resource.MustParse("128Mi")}, Limits: v1.ResourceList{v1.ResourceCPU: resource.MustParse("2"), v1.ResourceMemory: resource.MustParse("2Gi"), v1.ResourceEphemeralStorage: resource.MustParse("8Gi")}}}
}
func (k *Kubernetes) homePod(id uuid.UUID) *v1.Pod {
	p := k.pod(id, "home")
	p.Spec.Volumes = []v1.Volume{{Name: "home", VolumeSource: v1.VolumeSource{PersistentVolumeClaim: &v1.PersistentVolumeClaimVolumeSource{ClaimName: p.Name}}}}
	h := containerSpec("home", k.helper)
	h.Args = []string{"idle"}
	h.VolumeMounts = []v1.VolumeMount{{Name: "home", MountPath: "/volume"}}
	p.Spec.TerminationGracePeriodSeconds = ptr.To(int64(10))
	p.Spec.Containers = []v1.Container{h}
	p.Spec.ActiveDeadlineSeconds = ptr.To(int64(1900))
	return p
}
func (k *Kubernetes) claim(ctx context.Context, id uuid.UUID) error {
	pvc := &v1.PersistentVolumeClaim{ObjectMeta: meta.ObjectMeta{Name: agentName(id), Labels: k.labels(id, "home")}, Spec: v1.PersistentVolumeClaimSpec{
		StorageClassName: ptr.To(k.storageClass), AccessModes: []v1.PersistentVolumeAccessMode{v1.ReadWriteOncePod}, Resources: v1.VolumeResourceRequirements{Requests: v1.ResourceList{v1.ResourceStorage: k.homeSize.DeepCopy()}}}}
	claims := k.core.PersistentVolumeClaims(k.ns)
	_, err := claims.Create(ctx, pvc, meta.CreateOptions{})
	if !apierrors.IsAlreadyExists(err) {
		return err
	}
	old, err := claims.Get(ctx, pvc.Name, meta.GetOptions{})
	if err != nil {
		return err
	}
	if old.Spec.StorageClassName == nil || *old.Spec.StorageClassName != k.storageClass {
		return fmt.Errorf("home %s needs an explicit storage class migration before using %q", old.Name, k.storageClass)
	}
	if old.Labels[agentKey] != id.String() || old.Labels[runnerKey] != k.runner || !slices.Equal(old.Spec.AccessModes, pvc.Spec.AccessModes) || old.DeletionTimestamp != nil {
		return errors.New("home ownership or access mismatch")
	}
	return nil
}
func envVars(m map[string]string) []v1.EnvVar {
	var out []v1.EnvVar
	for _, key := range slices.Sorted(maps.Keys(m)) {
		out = append(out, v1.EnvVar{Name: key, Value: m[key]})
	}
	return out
}
func (k *Kubernetes) sandboxPod(s StartSandbox, env []string, mount string) *v1.Pod {
	p := k.homePod(s.AgentID)
	p.Labels[roleKey] = "agent"
	p.Spec.ActiveDeadlineSeconds = nil
	// Do not inherit host search suffixes. A refused query for a host
	// suffix can terminate lookup before the agent's service subdomain.
	p.Spec.DNSPolicy = v1.DNSNone
	p.Spec.DNSConfig = &v1.PodDNSConfig{Nameservers: []string{k.dnsServer}, Options: []v1.PodDNSConfigOption{{Name: "ndots", Value: ptr.To("1")}}, Searches: []string{p.Name + "." + k.ns + ".svc." + k.clusterDomain}}
	p.Spec.Volumes = append(p.Spec.Volumes, v1.Volume{Name: "stage", VolumeSource: v1.VolumeSource{EmptyDir: &v1.EmptyDirVolumeSource{}}})
	init := p.Spec.Containers[0].DeepCopy()
	init.Name = "prepare"
	init.Args = []string{"gate"}
	init.VolumeMounts = append(init.VolumeMounts, v1.VolumeMount{Name: "stage", MountPath: "/stage"})
	p.Spec.InitContainers = []v1.Container{*init}
	c := containerSpec("agent", s.Image)
	c.Resources.Requests[v1.ResourceCPU] = resource.MustParse("500m")
	c.Resources.Requests[v1.ResourceMemory] = resource.MustParse("1Gi")
	c.Resources.Limits[v1.ResourceMemory] = resource.MustParse("6Gi")
	c.VolumeMounts = []v1.VolumeMount{{Name: "home", MountPath: sandboxHome, SubPath: "homes/" + s.AgentID.String()}}
	if mount != "" {
		c.VolumeMounts = append(c.VolumeMounts, v1.VolumeMount{Name: "stage", MountPath: mount, SubPath: "engine", ReadOnly: true})
	}
	vars := map[string]string{}
	maps.Copy(vars, s.Env)
	vars["HOME"] = sandboxHome
	vars["COVEY_HOME"] = sandboxHome
	proxy := egressURLWithCreds("http://"+k.proxyService+".svc."+k.clusterDomain+":8495", s.AgentID.String(), s.EgressToken)
	for _, kv := range append(env, proxyEnvVars(proxy, "localhost,127.0.0.1,::1")...) {
		key, value, _ := strings.Cut(kv, "=")
		vars[key] = value
	}
	c.Env = envVars(vars)
	p.Spec.Containers = append(p.Spec.Containers, c)
	return p
}
func (k *Kubernetes) Start(ctx context.Context, s StartSandbox) (string, []sandbox.ServiceRun, error) {
	began := time.Now()
	success := false
	defer func() { k.stats.record(began, success) }()
	ctx, cancel := context.WithTimeout(ctx, 30*time.Minute)
	defer cancel()
	if s.AgentID == uuid.Nil || s.OrgID != k.node.OrgID || s.EgressToken == "" || !slices.Contains(k.node.Images, s.Image) {
		return "", nil, errors.New("invalid agent, organisation, egress token or unapproved image")
	}
	if err := k.checkIsolation(ctx); err != nil {
		return "", nil, err
	}
	if err := k.claim(ctx, s.AgentID); err != nil {
		return "", nil, err
	}
	env, src, dst, err := k.engine.resolveEngine(ctx, s)
	if err != nil {
		return "", nil, err
	}
	p, err := k.createWithEnv(ctx, k.sandboxPod(s, env, dst))
	if err != nil {
		return "", nil, err
	}
	defer func() {
		if !success {
			k.discard(p)
		}
	}()
	if _, err = k.await(ctx, p, "prepare"); err != nil {
		return "", nil, err
	}
	if src != "" {
		r, w := io.Pipe()
		defer r.Close()
		go func() {
			tw := tar.NewWriter(w)
			e := tw.AddFS(os.DirFS(src))
			w.CloseWithError(errors.Join(e, tw.Close()))
		}()
		if err = k.exec(ctx, p.Name, "prepare", "engine", r, io.Discard); err != nil {
			return "", nil, err
		}
	}
	if err = k.serviceNetwork(ctx, p, s.AgentID); err != nil {
		return "", nil, err
	}
	runs, err := k.AddServices(ctx, s.AgentID, p.Name, s.Services)
	if err != nil {
		return "", nil, err
	}
	s.Env = nil
	s.EngineAuth = ""
	s.EgressToken = ""
	s.Services = nil
	if err = k.exchange(ctx, k.node, nil, "", homeRequest{Agent: s.AgentID, Restore: &s}, p.Name, "prepare"); err != nil {
		return "", nil, err
	}
	if _, err = k.await(ctx, p, "agent"); err != nil {
		return "", nil, err
	}
	success = true
	return p.Name, runs, nil
}

// Send only references in the Pod request. The init gate cannot release
// the agent until its immutable Secret has been created. Use a fresh name
// for every incarnation so a replacement never reads an old token.
func (k *Kubernetes) createWithEnv(ctx context.Context, p *v1.Pod) (*v1.Pod, error) {
	name := p.Name + "-env-" + uuid.NewString()
	data := map[string][]byte{}
	for i := range p.Spec.Containers {
		for j := range p.Spec.Containers[i].Env {
			v := &p.Spec.Containers[i].Env[j]
			key := fmt.Sprintf("c%d-%d", i, j)
			data[key] = []byte(v.Value)
			v.Value = ""
			v.ValueFrom = &v1.EnvVarSource{SecretKeyRef: &v1.SecretKeySelector{LocalObjectReference: v1.LocalObjectReference{Name: name}, Key: key}}
		}
	}
	created, err := k.core.Pods(k.ns).Create(ctx, p, meta.CreateOptions{})
	if err != nil || len(data) == 0 {
		return created, err
	}
	secret := &v1.Secret{ObjectMeta: meta.ObjectMeta{Name: name, Labels: p.Labels, OwnerReferences: owner(created)}, Type: v1.SecretTypeOpaque, Immutable: ptr.To(true), Data: data}
	if _, err = k.core.Secrets(k.ns).Create(ctx, secret, meta.CreateOptions{}); err != nil {
		k.discard(created)
		return nil, fmt.Errorf("provision environment for %s: %w", p.Name, err)
	}
	return created, nil
}

func owner(p *v1.Pod) []meta.OwnerReference {
	return []meta.OwnerReference{{APIVersion: "v1", Kind: "Pod", Name: p.Name, UID: p.UID}}
}
func (k *Kubernetes) serviceNetwork(ctx context.Context, p *v1.Pod, id uuid.UUID) error {
	md := meta.ObjectMeta{Name: p.Name, OwnerReferences: owner(p), Labels: k.labels(id, "service")}
	svc := k.labels(id, "service")
	_, e := k.core.Services(k.ns).Create(ctx, &v1.Service{ObjectMeta: md, Spec: v1.ServiceSpec{ClusterIP: v1.ClusterIPNone, Selector: svc, Ports: []v1.ServicePort{{Name: "dns-record", Port: 1}}}}, meta.CreateOptions{})
	if e != nil {
		return e
	}
	// Only the owning agent may initiate connections. Select both directions
	// for services and give them no egress rules, including DNS.
	for _, in := range []bool{true, false} {
		md.Name = p.Name + "-out"
		spec := netv1.NetworkPolicySpec{PodSelector: meta.LabelSelector{MatchLabels: p.Labels}, PolicyTypes: []netv1.PolicyType{netv1.PolicyTypeEgress}, Egress: []netv1.NetworkPolicyEgressRule{{To: []netv1.NetworkPolicyPeer{{PodSelector: &meta.LabelSelector{MatchLabels: svc}}}}}}
		if in {
			md.Name = p.Name + "-in"
			spec = netv1.NetworkPolicySpec{PodSelector: meta.LabelSelector{MatchLabels: svc}, PolicyTypes: []netv1.PolicyType{netv1.PolicyTypeIngress, netv1.PolicyTypeEgress}, Ingress: []netv1.NetworkPolicyIngressRule{{From: []netv1.NetworkPolicyPeer{{PodSelector: &meta.LabelSelector{MatchLabels: p.Labels}}}}}}
		}
		if _, e = k.net.NetworkPolicies(k.ns).Create(ctx, &netv1.NetworkPolicy{ObjectMeta: md, Spec: spec}, meta.CreateOptions{}); e != nil {
			return e
		}
	}
	return nil
}
func (k *Kubernetes) AddServices(ctx context.Context, id uuid.UUID, name string, services []sandbox.Service) (runs []sandbox.ServiceRun, err error) {
	services, err = sandbox.ValidateServices(services)
	if err != nil || len(services) == 0 {
		return nil, err
	}
	if err := k.checkIsolation(ctx); err != nil {
		return nil, err
	}
	pods := k.core.Pods(k.ns)
	a, err := pods.Get(ctx, name, meta.GetOptions{})
	if err != nil {
		return nil, err
	}
	if a.Name != agentName(id) || a.Labels[runnerKey] != k.runner || a.Labels[roleKey] != "agent" || a.DeletionTimestamp != nil {
		return nil, errors.New("invalid service owner")
	}
	var created []*v1.Pod
	defer func() {
		if err != nil {
			for _, p := range created {
				k.discard(p)
			}
		}
	}()
	for _, s := range services {
		image := os.Getenv("COVEY_SERVICE_" + strings.ToUpper(strings.NewReplacer(":", "_", "-", "_", ".", "_").Replace(s.Image)))
		if !pinnedImage.MatchString(image) {
			return nil, fmt.Errorf("service image %q not approved", s.Image)
		}
		p := k.pod(id, "service")
		p.Name = "s-" + strings.ReplaceAll(id.String(), "-", "")[:28] + "-" + s.Name
		p.OwnerReferences = owner(a)
		p.Spec.Hostname = s.Name
		p.Spec.Subdomain = name
		c := containerSpec("service", image)
		vars := map[string]string{}
		maps.Copy(vars, s.Env)
		var data string
		switch strings.Split(s.Image, ":")[0] {
		case "postgres":
			data = "/var/lib/postgresql/data"
			vars["PGDATA"] = data + "/pgdata"
		case "mariadb":
			data = "/var/lib/mysql"
		case "redis":
			data = "/data"
		default:
			return nil, errors.New("unsupported service")
		}
		c.Env = envVars(vars)
		c.VolumeMounts = []v1.VolumeMount{{Name: "data", MountPath: data}}
		p.Spec.Volumes = []v1.Volume{{Name: "data", VolumeSource: v1.VolumeSource{EmptyDir: &v1.EmptyDirVolumeSource{SizeLimit: ptr.To(resource.MustParse("4Gi"))}}}}
		p.Spec.Containers = []v1.Container{c}
		p, err = k.createWithEnv(ctx, p)
		if err != nil {
			return nil, err
		}
		created = append(created, p)
		st, e := k.await(ctx, p, "service")
		if e != nil {
			return nil, e
		}
		runs = append(runs, sandbox.ServiceRun{Name: s.Name, Image: s.Image, ImageID: st.ImageID})
	}
	return runs, nil
}
func (k *Kubernetes) discard(p *v1.Pod) {
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	if err := k.remove(ctx, p.Name, p.UID); err != nil {
		k.node.Log.Error("cleanup failed", "pod", p.Name, "err", err)
	}
}
func (k *Kubernetes) remove(ctx context.Context, name string, uid types.UID) error {
	pods := k.core.Pods(k.ns)
	e := pods.Delete(ctx, name, meta.DeleteOptions{Preconditions: &meta.Preconditions{UID: &uid}, PropagationPolicy: ptr.To(meta.DeletePropagationForeground)})
	if apierrors.IsNotFound(e) {
		return nil
	}
	if e != nil {
		return e
	}
	for {
		p, e := pods.Get(ctx, name, meta.GetOptions{})
		if apierrors.IsNotFound(e) || e == nil && p.UID != uid {
			return nil
		}
		if e != nil {
			return e
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(300 * time.Millisecond):
		}
	}
}
func (k *Kubernetes) Stop(ctx context.Context, name string) error {
	p, e := k.core.Pods(k.ns).Get(ctx, name, meta.GetOptions{})
	if apierrors.IsNotFound(e) {
		return nil
	}
	if e != nil {
		return e
	}
	if p.Labels[runnerKey] != k.runner || p.Labels[roleKey] != "agent" {
		return errors.New("foreign sandbox")
	}
	return k.remove(ctx, name, p.UID)
}
func (k *Kubernetes) Running(ctx context.Context) ([]RunningSandbox, error) {
	list, e := k.core.Pods(k.ns).List(ctx, meta.ListOptions{LabelSelector: runnerKey + "=" + k.runner})
	if e != nil {
		return nil, e
	}
	var found []RunningSandbox
	for i := range list.Items {
		p := &list.Items[i]
		if p.DeletionTimestamp != nil || p.Labels[roleKey] == "service" {
			continue
		}
		id, e := uuid.Parse(p.Labels[agentKey])
		if e != nil {
			continue
		}
		if p.Labels[roleKey] == "agent" && (statusOf(p, "agent").State.Running != nil || statusOf(p, "prepare").State.Terminated != nil && statusOf(p, "prepare").State.Terminated.ExitCode == 0 && p.Status.Phase != v1.PodFailed) {
			found = append(found, RunningSandbox{AgentID: id, Container: p.Name})
		} else {
			k.discard(p)
		}
	}
	return found, nil
}
func statusOf(p *v1.Pod, name string) v1.ContainerStatus {
	for _, l := range [][]v1.ContainerStatus{p.Status.InitContainerStatuses, p.Status.ContainerStatuses} {
		for _, s := range l {
			if s.Name == name {
				return s
			}
		}
	}
	return v1.ContainerStatus{}
}

// The kubelet can observe the Pod before createWithEnv has created its
// Secret. Retry only that exact lookup, never a missing key or another Secret.
func waitingForEnvSecret(p *v1.Pod, container, message string) bool {
	for _, c := range p.Spec.Containers {
		if c.Name != container {
			continue
		}
		for _, env := range c.Env {
			if env.ValueFrom == nil || env.ValueFrom.SecretKeyRef == nil {
				continue
			}
			name := env.ValueFrom.SecretKeyRef.Name
			if strings.HasPrefix(name, p.Name+"-env-") && message == fmt.Sprintf("secret %q not found", name) {
				return true
			}
		}
	}
	return false
}

func (k *Kubernetes) await(ctx context.Context, p *v1.Pod, name string) (v1.ContainerStatus, error) {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Minute)
	defer cancel()
	for {
		current, e := k.core.Pods(k.ns).Get(ctx, p.Name, meta.GetOptions{})
		if e != nil {
			return v1.ContainerStatus{}, e
		}
		st := statusOf(current, name)
		if current.UID != p.UID || current.DeletionTimestamp != nil || current.Status.Phase == v1.PodFailed || st.State.Terminated != nil {
			return st, fmt.Errorf("%s stopped before ready", name)
		}
		if st.State.Running != nil {
			return st, nil
		}
		if name == "agent" && statusOf(current, "prepare").State.Terminated != nil && statusOf(current, "prepare").State.Terminated.ExitCode != 0 {
			return st, errors.New("initialization failed")
		}
		if w := st.State.Waiting; w != nil && (w.Reason == "ImagePullBackOff" || w.Reason == "InvalidImageName" || (w.Reason == "CreateContainerConfigError" && !waitingForEnvSecret(current, name, w.Message))) {
			return st, errors.New(w.Reason)
		}
		select {
		case <-ctx.Done():
			return st, ctx.Err()
		case <-time.After(time.Second):
		}
	}
}
func (k *Kubernetes) Wait(ctx context.Context, name string) string {
	pods := k.core.Pods(k.ns)
	var uid types.UID
	for ctx.Err() == nil {
		p, e := pods.Get(ctx, name, meta.GetOptions{})
		if apierrors.IsNotFound(e) {
			return "deleted"
		}
		if e != nil {
			select {
			case <-ctx.Done():
				return ctx.Err().Error()
			case <-time.After(time.Second):
			}
			continue
		}
		if uid != "" && uid != p.UID {
			return "replaced"
		}
		uid = p.UID
		if st := statusOf(p, "agent").State.Terminated; st != nil {
			k.discard(p)
			return st.Reason
		}
		if p.Status.Phase == v1.PodFailed {
			k.discard(p)
			return "pod failed"
		}
		w, e := pods.Watch(ctx, meta.ListOptions{FieldSelector: fields.OneTermEqualSelector("metadata.name", name).String(), ResourceVersion: p.ResourceVersion})
		if e != nil {
			select {
			case <-ctx.Done():
				return ctx.Err().Error()
			case <-time.After(time.Second):
			}
			continue
		}
		select {
		case <-ctx.Done():
			w.Stop()
			return ctx.Err().Error()
		case event, ok := <-w.ResultChan():
			w.Stop()
			if ok && event.Type == watch.Deleted {
				return "deleted"
			}
		}
	}
	return ctx.Err().Error()
}
func (k *Kubernetes) imageIDOf(ctx context.Context, name string) string {
	p, e := k.core.Pods(k.ns).Get(ctx, name, meta.GetOptions{})
	if e != nil {
		return ""
	}
	return statusOf(p, "agent").ImageID
}
func (k *Kubernetes) HasImage(ctx context.Context, image string) bool {
	list, e := k.core.Pods(k.ns).List(ctx, meta.ListOptions{LabelSelector: runnerKey + "=" + k.runner})
	if e != nil {
		return false
	}
	for _, p := range list.Items {
		for _, c := range p.Spec.Containers {
			if c.Image == image && statusOf(&p, c.Name).ImageID != "" {
				return true
			}
		}
	}
	return false
}
func (k *Kubernetes) Check(ctx context.Context, q Check) ([]string, map[string]bool) {
	var issues []string
	present := map[string]bool{}
	for _, image := range slices.Concat(q.Images, q.Report) {
		present[image] = k.HasImage(ctx, image)
		if slices.Contains(q.Images, image) && !slices.Contains(k.node.Images, image) {
			issues = append(issues, "unapproved image "+image)
		}
	}
	return issues, present
}
func (k *Kubernetes) Pull(ctx context.Context, image string) (string, error) {
	return k.PullWatched(ctx, image, nil)
}
func (k *Kubernetes) PullWatched(ctx context.Context, image string, _ func(PullProgress)) (string, error) {
	if !slices.Contains(k.node.Images, image) {
		return "", errors.New("unapproved image")
	}
	if err := k.checkIsolation(ctx); err != nil {
		return "", err
	}
	p := k.pod(uuid.New(), "pull")
	p.Spec.ActiveDeadlineSeconds = ptr.To(int64(660))
	c := containerSpec("pull", image)
	c.ImagePullPolicy = v1.PullAlways
	c.Command = []string{"/bin/sleep", "30"}
	p.Spec.Containers = []v1.Container{c}
	p, e := k.core.Pods(k.ns).Create(ctx, p, meta.CreateOptions{})
	if e != nil {
		return "", e
	}
	defer k.discard(p)
	st, e := k.await(ctx, p, "pull")
	return st.ImageID, e
}
