# Optional Kubernetes runner deployment

This example targets the optional Kubernetes runner build. It does not change
the default Docker installation. Use a disposable cluster first. The templates
assume Kubernetes 1.33 or later, the cluster.local domain, a CNI enforcing
NetworkPolicy, CSI ReadWriteOncePod support and an installed runsc handler.
Keep the runner and sandbox namespaces dedicated to a single organisation.

The example uses a separate DNS forwarder and standard NetworkPolicy. It does
not require a particular cloud provider. The control plane is optional. The
runner connects to an existing HTTPS endpoint if you skip the control stage.

Use the [Kubernetes runner guide](../../docs/en/operations/kubernetes-runner.md)
for the build, supported settings and storage migration procedure.

## Prepare

Build the runner from Dockerfile.runner.kubernetes, the base sandbox from
Dockerfile.sandbox and, for a new control plane, the main Dockerfile. Publish
the images where your nodes can pull them. The example uses node-level image
access and rejects sandbox Pod pull secrets. Use immutable image references.

Export the following non-secret values in your shell.

| Variable | Required value |
|---|---|
| CONTROL_HOST | HTTPS hostname without scheme or path |
| CONTROL_IP | Dedicated public IPv4 address of CONTROL_HOST, distinct from any API endpoint |
| API_IPS, API_PORT | Comma-separated API server IPv4 addresses and their common TCP port as seen by the CNI. For a single endpoint, API_IP also works instead of API_IPS |
| NODELOCAL_DNS_IP | Optional link-local IPv4 address of the node DNS cache |
| INGRESS_NAMESPACE, INGRESS_APP | For an in-cluster ingress, the controller namespace and its app.kubernetes.io/name Pod label. Set both before rendering the network stage |
| INGRESS_HTTPS_PORT | Ingress controller Pod target port for HTTPS, defaults to 443 |
| DATABASE_IP | External PostgreSQL IPv4 address for a new control plane |
| CONTROL_EGRESS | Required for a new control plane. Comma-separated IPv4:TCP-port pairs for its outbound integrations |
| STORAGE_CLASS | A CSI class with ReadWriteOncePod and fsGroup support |
| RUNNER_IMAGE, SANDBOX_IMAGE | The published runner and base sandbox by digest |
| POSTGRES_IMAGE, MARIADB_IMAGE, REDIS_IMAGE | Tested non-root digests for PostgreSQL 16, MariaDB 11.4 and Redis 7 test services |
| DNS_IMAGE | CoreDNS digest with forward, errors and template plugins |
| CONTROL_IMAGE, INGRESS_CLASS | Only for a new control plane |

Run from this directory. The renderer uses the Python 3 standard library.
It validates input syntax. Verify each digest's origin separately. Run one
step at a time and stop if any command fails.

## Establish isolation before deploying the runner

Label and taint the runsc worker nodes with `covey.work/runtime=gvisor`
and effect `NoSchedule`. Review the quota and the cluster-scoped RuntimeClass
name. If your cluster already provides a class, adapt the example to match it.
Check that the handler actually runs gVisor. Never provide a fallback handler.

```sh
python3 test_render.py
kubectl apply -f baseline.yaml
python3 render.py admission | kubectl apply -f -
python3 render.py network | kubectl apply -f -
kubectl -n covey rollout status deployment/covey-dns
kubectl get validatingadmissionpolicy covey-sandbox covey-agent-links covey-storage covey-services covey-environment -o yaml
```

Check policy status for CEL type errors and confirm all five bindings enforce
Deny. The default deny must be effective before granting work. The DNS service
forwards the proxy and sandbox zones to cluster DNS. Other zones are refused.
An agent can query names in the sandbox zone. Network policies enforce which
endpoints it can contact. For stricter name privacy add per-agent DNS filtering.
The DNS policy assumes post-DNAT endpoint matching on port 1053. If your CNI
filters before Service translation, allow only the resolver Service IP on
TCP/UDP 53 as well. Test both direct and Service paths.

The forwarder has two replicas with a preference for different nodes. Verify
placement and test failover. Cluster DNS is selected by `k8s-app=kube-dns`
in kube-system. With NodeLocal DNSCache, set `NODELOCAL_DNS_IP` to its actual
link-local address (often `169.254.20.10`) before rendering. The runner,
forwarder and optional control plane then also get TCP/UDP 53 to that single
address. Agents still have to use the filtering forwarder. Verify host traffic
enforcement with your CNI, including direct queries from agents to the cache.

### API and control endpoint routing

Both namespaces start with default deny. List every API backend, for example
`API_IPS=10.0.1.1,10.0.1.2,10.0.1.3` and `API_PORT=6443`. Use the addresses
and port actually evaluated by your CNI. Managed upgrades may rotate these
addresses. Add new endpoints before an upgrade, check API connectivity and
remove retired addresses afterwards. For a self-hosted API on Cilium, use
a CiliumNetworkPolicy selecting only the runner with `toEntities: [kube-apiserver]`
and the API TCP port where host identity matching is required. Verify the
effective rules before accepting work.

For an external control plane, leave the three ingress settings unset. For a
control plane in the same cluster, set the ingress settings before the network
stage. The runner can then reach both the public HTTPS address on 443 and
the selected ingress controller Pods on the target port after load balancer
translation. Use a label unique to the trusted controller in its namespace.
Check any ingress policy on those Pods as well. Private-only load balancer
addresses (including private MetalLB pools) require a separate public HTTPS
front end for this example. Host-networked controllers require site-specific
CNI rules. Verify the WebSocket connection from the runner.

The proxy checks both the hostname allowlist and the static public IPs in
`COVEY_PROXY_DESTINATION_IPS`. It supports HTTP on 80 and HTTPS on 443.
The example permits **only 443** to the control address. For model providers,
Git or other destinations, update both lists and add exact runner egress
rules for the same addresses and required ports. Engine downloads also need
specific runner egress rules. Keep API endpoints out of the proxy list and
coordinate DNS changes with IP pin updates. Keep service Pods offline.

The runner can exec into sandbox Pods. Its Secret access is create-only.
Admission requires immutable Opaque Secrets owned by Pods and restricts
environment references to the Pod's own name prefix. Protect Secrets at rest
and check garbage collection after Pod deletion.

## Optional new control plane

Provide an external PostgreSQL instance with pgvector and a TLS certificate
in Secret covey-tls. Set up an ingress controller with WebSocket support.
Set the ingress namespace and Pod label as described above. The control plane
accepts traffic only from those Pods on TCP 8494.

Set `CONTROL_EGRESS` to the destinations required by your installation.
Each pair grants a single /32 and TCP port to the control plane only. For
example, a catalogue server at 192.0.2.10 and a mail relay at 192.0.2.11
would use `192.0.2.10:443,192.0.2.11:587`. Replace these documentation
addresses with actual endpoints before applying.

Include marketplace and plugin downloads, workplace and engine catalogues,
OIDC discovery, keys and token endpoints, mail, push and telemetry as enabled.
Include redirect targets and maintain the list when CDN addresses rotate.
DNS and PostgreSQL have separate rules. Test each enabled integration,
including a login and catalogue refresh. Readiness alone does not exercise
these connections.

Use your secret manager to create two Secrets in namespace covey.

- covey-control holds COVEY_DATABASE_URL and a persistent COVEY_MASTER_KEY
  created with `covey genkey`. Use a database role able to apply migrations.
- covey-bootstrap holds COVEY_ADMIN_EMAIL and a strong COVEY_ADMIN_PASSWORD.
  Only the bootstrap init container receives it.

```sh
python3 render.py control | kubectl apply -f -
kubectl -n covey rollout status deployment/covey
```

The example keeps the built-in home store on a 16 GiB claim. Back up
PostgreSQL, the store and the master key separately. For an existing control
plane configure the same base image digest and enable the home store. Disable
the built-in runner only if you intend to move all execution off that host.

## Register and start one external runner

Generate a one-time registration token for the organisation. Use a trusted
workstation, protect the generated file and avoid logging credentials.
The command below expects the registration token in REGISTRATION_TOKEN.

```sh
umask 077
config_dir="$(mktemp -d)"
covey-runner register --no-service --url "https://$CONTROL_HOST" \
  --token "$REGISTRATION_TOKEN" --config "$config_dir/runner.toml" \
  --work-dir /work --max-sandboxes 3 --image "$SANDBOX_IMAGE"
unset REGISTRATION_TOKEN
kubectl -n covey create secret generic covey-runner --from-file="$config_dir/runner.toml"
RESOLVER_IP="$(kubectl -n covey get service covey-dns -o jsonpath='{.spec.clusterIP}')" &&
  RESOLVER_IP="$RESOLVER_IP" python3 render.py runner | kubectl apply -f -
kubectl -n covey rollout status deployment/covey-runner
```

Store the registered token securely, then remove the temporary copy. Reuse
the same identity across upgrades. The runner serves its proxy on port 8495.
Metrics on port 9090 are private. Add an ingress policy for your metrics
collector if needed. To add profiles, update the control-plane overrides,
runner image list and admission allowlist together.

## Retire unused homes

The quota covers ten retained 32 GiB claims, including sleeping agents.
The runner never deletes claims. Raise both storage and claim quotas before
onboarding more agents, or retire unused homes explicitly. List claims with
`kubectl -n covey-sandboxes get pvc -L covey.work/agent,covey.work/runner`.
Confirm the agent is retired, stop all writers, verify a recent snapshot by
restoring on disposable storage and check CSI detachment. Review the PV
reclaim policy before an administrator deletes only the retired claim.
A retained PV may need separate cleanup. Never delete a sleeping agent's PVC
to make room for a new one.

## Acceptance and removal

1. Confirm the runner is connected in Covey. Start a base sandbox. Check the
   actual runtime, UID, absent service-account token and agent-specific claim.
2. Run two agents with identically named temporary Redis services. Each must
   reach its own service. Verify cross-agent traffic, the API server, metadata
   addresses, unapproved hosts and direct internet access are blocked.
3. Exercise home file operations, sleep and wake, runner restart and recovery
   from a snapshot on a disposable claim. Confirm removal of test services.
4. Pause the runner, stop agents and confirm successful home sync before
   scaling down. Delete only the resources you own. Deleting a namespace can
   destroy all of its PVCs. Keep admission and default deny until the last
   sandbox is gone. Check backups before retiring either namespace.
