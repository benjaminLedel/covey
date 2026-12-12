# Kubernetes runner (experimental)

A registered runner can start one Pod per agent. The built-in runner and
registered runners without a provider setting continue to use Docker. The
runner protocol, daemon and web interface stay the same. Kubernetes requires
a separate runner build and explicit selection at runtime. The standard
binaries do not link client-go.

```sh
go build -tags kubernetes -o covey-runner-kubernetes ./cmd/covey-runner
go test -tags kubernetes ./internal/runner ./cmd/covey-runner
```

## Prepare the cluster

Use one sandbox namespace per runner identity and organisation. Run the
runner itself outside that namespace. Keep its credentials, cache and API
access separate from the Pods it creates.

Install the runsc handler and create a RuntimeClass called `gvisor` with
handler `runsc`. Use a node selector and toleration on that class.
Label and taint the selected workers with `covey.work/runtime=gvisor`
and effect `NoSchedule`. Test the runtime on those nodes. A missing class or
handler must leave the workload unable to run. The runner never retries with
the default runtime.

**Complete the site policies before accepting work.** Start with
default deny in both directions. Enforce the restricted Pod Security Standard.
Bind only the following namespace-scoped permissions to the runner.

| Resource | Verbs |
|---|---|
| pods | get, list, watch, create, delete |
| pods/exec | get, create |
| persistentvolumeclaims | get, create |
| services | create |
| networkpolicies.networking.k8s.io | create |

1. Use a CNI that enforces NetworkPolicy. Allow Pods labelled
   `covey.work/role=agent` to reach the runner proxy on TCP 8495 and a
   controlled resolver on UDP and TCP 53. Restrict DNS queries to the proxy
   and the agent's service subdomain using a filtering resolver or CNI.
   Permit the daemon's WebSocket to the control endpoint through the proxy
   or a narrowly scoped rule as required by the client. Check the effective
   policy including additive rules from the platform.
2. Enforce the RuntimeClass, approved digest references, labels, volume types,
   claim ownership, disabled token mounts and service account at admission.
   Deny Secret and projected credential references. Restrict Service and
   NetworkPolicy creation to the agent-specific selectors and headless
   Services used here. Pod creation and exec are powerful privileges even
   without Secret read access. Never share this namespace with other workloads.
3. Choose a CSI StorageClass supporting ReadWriteOncePod and filesystem
   group 1001. Set quotas and a retention policy for the claims. Keep the
   runner token and control-plane master key independent of the volume.

## Register and configure

Build the image from the repository root with
`docker build -f Dockerfile.runner.kubernetes -t covey-runner:local .`. Publish it to
your registry and use its digest for both the runner and the helper.
Register with the normal `covey-runner register` flow. Mount the resulting
secret at `/config/runner.toml`, provide a writable `work_dir` for the
engine cache and set `images` to the approved sandbox references with
SHA-256 digests. Match these references in the control plane. Set
`egress_enforce = true`, `egress_isolation = "proxy"` and
`egress_listen_addr = ":8495"`. Include the control hostname in
`egress_allow`. The proxy settings alone cannot block direct traffic.

Run one replica with a Recreate strategy using the `covey-runner` ServiceAccount
in the `covey` namespace. Expose port 8495 through an internal Service named
`covey-runner`. Restrict access to the metrics endpoint on port 9090.
To disable local execution set `COVEY_BUILTIN_RUNNER=off` on the control plane.

| Runner environment variable | Value |
|---|---|
| COVEY_RUNNER_PROVIDER | `kubernetes` |
| COVEY_HELPER_IMAGE | Same runner image pinned with `@sha256:` and 64 lowercase hex digits |
| COVEY_CLUSTER_DNS | IP of the cluster DNS resolver |
| COVEY_STORAGE_CLASS | Required CSI StorageClass name |
| COVEY_HOME_SIZE | Defaults to `32Gi` for new claims |
| COVEY_SANDBOX_NAMESPACE | Defaults to `covey-sandboxes` |
| COVEY_RUNTIME_CLASS | Defaults to `gvisor` |
| COVEY_CLUSTER_DOMAIN | Defaults to `cluster.local` |
| COVEY_PROXY_SERVICE | Service and namespace, defaults to `covey-runner.covey` |
| COVEY_PULL_SECRET | Optional name in the sandbox namespace |
| COVEY_SERVICE_POSTGRES_16 | Approved digest reference for `postgres:16`. Map MariaDB and Redis in the same way, replacing dots and hyphens with underscores. |

## Check before use

Start two test agents with the same service name. Each should resolve its
own service and fail to reach the other's IP, the API server and unapproved
external hosts. Temporary PostgreSQL, MariaDB and Redis Pods use emptyDir.
Stopping the owner removes the dependent resources.

Write a marker, sync the home, restart the runner and confirm that it
rediscovers the agent. Stop and wake the agent and check the marker. On a
disposable fixture test recovery from a snapshot with the old writer fenced
and its claim gone. The helper uses exec streams for file and block operations.
The init container stages the engine and restores the working copy before
the daemon runs.

Check `/metrics` for active sandboxes, startup duration, failed starts and
snapshot failures. Image warming confirms one scheduled Pod only. Roll out
runner upgrades by replacing its image. Keep the registered identity stable.
