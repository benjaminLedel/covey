---
slug: kubernetes-runner
title: Kubernetes runner (experimental)
description: 'A registered runner that starts one Pod per agent instead of a Docker container: the separate build, how to select it and what it needs from the cluster.'
---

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

The [deployment example](../../../examples/kubernetes/README.md)
includes manifests for admission, networking, DNS and the runner.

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
a NetworkPolicy named `default-deny` selecting all Pods with an empty
selector, both Ingress and Egress policy types and no allow rules. The
runner checks that exact policy on startup and before starting sandboxes,
adding services or warming images. It refuses to proceed if the policy
is missing, unreadable, being deleted or incomplete. This check cannot prove
that the CNI enforces it or that another policy grants no additional access. Enforce the restricted Pod Security Standard.
Bind only the following namespace-scoped permissions to the runner.

| Resource | Verbs |
|---|---|
| pods | get, list, watch, create, delete |
| pods/exec | get, create |
| persistentvolumeclaims | get, create |
| services | create |
| networkpolicies.networking.k8s.io | create, plus get on `default-deny` only |
| secrets | create only, no get/list/watch |

1. Use a CNI that enforces NetworkPolicy. Allow Pods labelled
   `covey.work/role=agent` to reach the runner proxy on TCP 8495 and a
   filtering resolver on UDP and TCP 53 (or its backend port). Never allow
   unfiltered cluster DNS from agent Pods. Restrict DNS queries to the proxy
   and the agent's service subdomain using a filtering resolver or CNI.
   Permit the daemon's WebSocket to the control endpoint through the proxy
   or a narrowly scoped rule as required by the client. Check the effective
   policy including additive rules from the platform.
2. Enforce the RuntimeClass, approved digest references, labels, volume types,
   claim ownership, disabled token mounts and service account at admission.
   Permit only immutable Opaque Secrets controlled by the runner, named
   `<pod-name>-env-<uuid>` and owned by the Pod. Allow only the matching
   per-Pod secretKeyRef values. Reject unrelated references, projected
   volumes and service-account token Secrets. Restrict Service and
   NetworkPolicy creation to the agent-specific selectors and headless
   Services used here. Pod creation and exec are powerful privileges even
   without Secret read access. Never share this namespace with other workloads.
3. Choose a CSI StorageClass supporting ReadWriteOncePod and filesystem
   group 1001. Set quotas and a retention policy for the claims. Keep the
   runner token and control-plane master key independent of the volume.

Agent and service credentials travel in per-Pod Secrets. No plaintext
environment values go into the Pod request. Pod deletion triggers garbage
collection of these Secrets. Trust the runner, restrict exec access, protect
the control-plane datastore at rest and exclude Secret bodies from logs.
The service policy isolates both directions and grants no outgoing access.
Do not add other policies allowing service Pods to initiate connections.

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
| COVEY_CLUSTER_DNS | Service IP of the filtering resolver or CNI-filtered DNS endpoint |
| COVEY_PROXY_DESTINATION_IPS | Required comma-separated public IPs, including the control plane and any approved proxy destinations |
| COVEY_STORAGE_CLASS | Required CSI StorageClass name |
| COVEY_HOME_SIZE | Defaults to `32Gi` for new claims |
| COVEY_SANDBOX_NAMESPACE | Defaults to `covey-sandboxes` |
| COVEY_RUNTIME_CLASS | Defaults to `gvisor` |
| COVEY_CLUSTER_DOMAIN | Defaults to `cluster.local` |
| COVEY_PROXY_SERVICE | Service and namespace, defaults to `covey-runner.covey` |
| COVEY_PULL_SECRET | Optional name in the sandbox namespace |
| COVEY_SERVICE_POSTGRES_16 | Approved digest reference for `postgres:16`. Map MariaDB and Redis in the same way, replacing dots and hyphens with underscores. |

The Kubernetes proxy checks the resolved address on each dial as well as
the organisation's hostname allowlist. It accepts only configured public
addresses on ports 80 and 443. The example network policy opens only TCP 443
to the control plane. Use a public HTTPS control endpoint on 443. Private
destinations and alternative HTTPS ports such as 8443 are unsupported.
The proxy rejects shared CGNAT addresses and the well-known NAT64 prefix.
Keep cluster, metadata and API addresses out of the list.

IP pins are static. A hostname on the allowlist stops working when a CDN or
load balancer rotates to an unlisted IP. Before rotation, approve the new
addresses in both the network policy and `COVEY_PROXY_DESTINATION_IPS`,
restart the runner, verify connectivity and then retire the old addresses.
The runner's own Kubernetes client has separate access to the API.

## Storage and file transfers

Changing `COVEY_STORAGE_CLASS` does not move existing claims. Restore the
old setting if a mismatch stops an agent. For a planned migration, stop
writers, verify a fresh home snapshot and recovery on disposable storage,
retain the old volume for rollback and provision a replacement after fencing.
Keep the runner and agent identities. Verify the restored files before
retiring the old volume. Changing the requested size only affects new claims.

File operations on a remote home share the writer queue. A start, stop,
service addition or snapshot request cancels pending transfers for the same agent. Wait
for helper cleanup and retry interrupted transfers after the transition.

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
