# Optional Kubernetes runner deployment

This example targets the optional Kubernetes runner build. It does not change
the default Docker installation. Use a disposable cluster first. The templates
assume Kubernetes 1.33 or later, the cluster.local domain, a CNI enforcing
NetworkPolicy, CSI ReadWriteOncePod support and an installed runsc handler.
Keep the runner and sandbox namespaces dedicated to a single organisation.

The example uses a separate DNS forwarder and standard NetworkPolicy. It does
not require a particular cloud provider. The control plane is optional. The
runner connects to an existing HTTPS endpoint if you skip the control stage.

## Prepare

Build the runner from Dockerfile.runner.kubernetes, the base sandbox from
Dockerfile.sandbox and, for a new control plane, the main Dockerfile. Publish
the images where your nodes can pull them. The example uses node-level image
access and rejects sandbox Pod pull secrets. Use immutable image references.

Export the following non-secret values in your shell.

| Variable | Required value |
|---|---|
| CONTROL_HOST | HTTPS hostname without scheme or path |
| STORAGE_CLASS | A CSI class with ReadWriteOncePod and fsGroup support |
| RUNNER_IMAGE, SANDBOX_IMAGE | The published runner and base sandbox by digest |
| POSTGRES_IMAGE, MARIADB_IMAGE, REDIS_IMAGE | Tested non-root digests for PostgreSQL 16, MariaDB 11.4 and Redis 7 test services |
| DNS_IMAGE | CoreDNS digest with forward, errors and template plugins |
| CONTROL_IMAGE, INGRESS_CLASS | Only for a new control plane |

Run from this directory. The renderer uses the Python 3 standard library.
It validates input syntax. Verify each digest's origin separately.

## Establish isolation before deploying the runner

Label and taint the runsc worker nodes with `covey.work/runtime=gvisor`
and effect `NoSchedule`. Review the quota and the cluster-scoped RuntimeClass
name. If your cluster already provides a class, adapt the example to match it.
Check that the handler actually runs gVisor. Never provide a fallback handler.

```sh
set -eo pipefail
python3 test_render.py
kubectl apply -f baseline.yaml
python3 render.py admission | kubectl apply -f -
python3 render.py network | kubectl apply -f -
kubectl -n covey rollout status deployment/covey-dns
export RESOLVER_IP="$(kubectl -n covey get service covey-dns -o jsonpath='{.spec.clusterIP}')"
kubectl get validatingadmissionpolicy covey-sandbox covey-agent-links covey-storage covey-services -o yaml
```

Check policy status for CEL type errors and confirm all four bindings enforce
Deny. The default deny must be effective before granting work. The DNS service
forwards the proxy and sandbox zones to cluster DNS. Other zones are refused.
An agent can query names in the sandbox zone. Network policies enforce which
endpoints it can contact. For stricter name privacy add per-agent DNS filtering.
The DNS policy assumes post-DNAT endpoint matching on port 1053. If your CNI
filters before Service translation, allow only the resolver Service IP on
TCP/UDP 53 as well. Test both direct and Service paths.

The runner is trusted. It can create resources and exec into sandbox Pods.
Restrict its outbound access to the Kubernetes API, DNS, control plane,
approved engine sources and permitted proxy destinations using site policies.
Do not add general outbound rules in covey-sandboxes.

## Optional new control plane

Provide an external PostgreSQL instance with pgvector and a TLS certificate
in Secret covey-tls. Set up an ingress controller with WebSocket support.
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
python3 render.py runner | kubectl apply -f -
kubectl -n covey rollout status deployment/covey-runner
```

Store the registered token securely, then remove the temporary copy. Reuse
the same identity across upgrades. The runner serves its proxy on port 8495.
Metrics on port 9090 are private. Add an ingress policy for your metrics
collector if needed. To add profiles, update the control-plane overrides,
runner image list and admission allowlist together.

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
