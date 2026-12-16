"""Exercise the examples offline with synthetic image references."""
from pathlib import Path
import unittest
import runpy

# Isolated Python (-I) omits the script directory from sys.path.
render = runpy.run_path(str(Path(__file__).with_name("render.py")))["render"]

ENV = dict(STORAGE_CLASS="example-csi", CONTROL_HOST="covey.example.org",
           INGRESS_CLASS="ingress", INGRESS_NAMESPACE="ingress-system",
           INGRESS_APP="example-ingress", CONTROL_EGRESS="8.8.8.8:443,10.0.2.9:587",
           DATABASE_IP="10.0.2.3", API_IP="10.0.1.1", API_PORT="6443",
           CONTROL_IP="1.1.1.1", RESOLVER_IP="10.96.0.50")
for name in ("RUNNER", "SANDBOX", "CONTROL", "DNS", "POSTGRES", "MARIADB", "REDIS"):
    ENV[name + "_IMAGE"] = "registry.example.org/" + name.lower() + "@sha256:" + "a" * 64


class TestRender(unittest.TestCase):
    def test_scopes(self):
        for stage in ("network", "admission", "control", "runner"):
            self.assertNotIn("${", render(stage, ENV))
        admission = render("admission", ENV)
        runner = render("runner", ENV)
        for key in ("RUNNER_IMAGE", "POSTGRES_IMAGE", "MARIADB_IMAGE", "REDIS_IMAGE", "STORAGE_CLASS"):
            self.assertIn(ENV[key], admission)
            self.assertIn(ENV[key], runner)
        self.assertIn(ENV["SANDBOX_IMAGE"], admission)
        self.assertIn(ENV["SANDBOX_IMAGE"], render("control", ENV))
        self.assertNotIn("covey-bootstrap", runner)

    def test_isolation(self):
        baseline = Path(__file__).with_name("baseline.yaml").read_text()
        self.assertEqual(baseline.count("name: default-deny"), 2)
        self.assertEqual(baseline.count("policyTypes: [Ingress, Egress]"), 2)
        self.assertEqual(baseline.count("enforce-version: v1.33"), 2)
        self.assertIn("resourceNames: [default-deny]", baseline)
        self.assertIn("resources: [secrets]\n    verbs: [create]", baseline)
        admission = render("admission", ENV)
        self.assertIn("object.type == 'Opaque' && object.immutable == true", admission)
        self.assertIn("secretKeyRef.name.startsWith(object.metadata.name", admission)
        self.assertIn("[a-f0-9]{12}$'", admission)
        self.assertEqual(admission.count("validationActions: [Deny]"), 5)
        network = render("network", ENV)
        egress = network.split("name: runner-egress, namespace: covey}")[1].split("---")[0]
        self.assertIn("k8s-app: kube-dns", egress)
        self.assertIn("port: 6443", egress)
        self.assertIn("port: 443", egress)
        for key in ("API_IP", "CONTROL_IP"):
            self.assertIn(ENV[key] + "/32", egress)
        self.assertNotIn("0.0.0.0/0", network)
        self.assertIn('COVEY_PROXY_DESTINATION_IPS, value: "1.1.1.1"', render("runner", ENV))
        self.assertIn(ENV["DATABASE_IP"] + "/32", render("control", ENV))

    def test_control_egress(self):
        control = render("control", dict(ENV, STORAGE_CLASS="null", INGRESS_NAMESPACE="true"))
        self.assertIn('storageClassName: "null"', control)
        self.assertIn('kubernetes.io/metadata.name: "true"', control)
        self.assertIn('app.kubernetes.io/name: "example-ingress"', control)
        for dest in ENV["CONTROL_EGRESS"].split(","):
            ip, port = dest.split(":")
            self.assertIn(f"cidr: {ip}/32}}\n    ports: [{{protocol: TCP, port: {port}}}]", control)
            self.assertNotIn(ip, render("network", ENV))
        self.assertNotIn("0.0.0.0/0", control)
        for value in ("", "0.0.0.0/0:443", "10.0.1.1:443", "10.0.2.3:80", "8.8.8.8:0",
                      "8.8.8.8", "8.8.8.8:443,"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                render("control", dict(ENV, CONTROL_EGRESS=value))

    def test_api_backends_and_ingress(self):
        env = dict(ENV, API_IPS="10.0.1.1,10.0.1.2,10.0.1.3", INGRESS_HTTPS_PORT="8443")
        del env["API_IP"]
        network = render("network", env)
        for ip in env["API_IPS"].split(","):
            self.assertIn(f"cidr: {ip}/32", network)
        self.assertIn('kubernetes.io/metadata.name: "ingress-system"', network)
        self.assertIn('app.kubernetes.io/name: "example-ingress"', network)
        self.assertIn("port: 8443", network)
        self.assertNotIn("port: 80}", network)
        for stage in ("network", "runner"):
            with self.assertRaises(ValueError):
                render(stage, dict(env, CONTROL_IP="1.1.1.1", API_IPS="10.0.1.1,1.1.1.1"))
        external = dict(ENV)
        del external["INGRESS_NAMESPACE"], external["INGRESS_APP"]
        self.assertNotIn("app.kubernetes.io/name", render("network", external))

    def test_node_local_dns(self):
        self.assertIn("replicas: 2", render("network", ENV))
        for stage, count in [("network", 2), ("control", 1)]:
            self.assertNotIn("169.254.20.10", render(stage, ENV))
            rendered = render(stage, dict(ENV, NODELOCAL_DNS_IP="169.254.20.10"))
            self.assertEqual(rendered.count("169.254.20.10/32"), count)
            for rule in rendered.split("---"):
                if "169.254.20.10" in rule:
                    self.assertNotIn("namespace: covey-sandboxes", rule)
                    self.assertIn("protocol: UDP, port: 53", rule)
                    self.assertIn("protocol: TCP, port: 53", rule)

    def test_bad_network_inputs(self):
        for key, value in [("API_IP", ENV["CONTROL_IP"]), ("API_IP", "10.1.2.3/8"),
                           ("CONTROL_IP", "192.168.1.1"), ("CONTROL_IP", "::1"),
                           ("API_IPS", "10.0.0.1"), ("INGRESS_APP", ""),
                           ("INGRESS_HTTPS_PORT", "0"), ("NODELOCAL_DNS_IP", "1.1.1.1"),
                           ("API_PORT", "65536"), ("API_PORT", "0"), ("API_PORT", "443,")]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                render("network", dict(ENV, **{key: value}))

    def test_bad_inputs(self):
        for key, value in [("RUNNER_IMAGE", "runner:latest"), ("CONTROL_HOST", "a\ninvalid"),
                           ("RESOLVER_IP", "127.0.0.1"), ("STORAGE_CLASS", "")]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                render("runner", dict(ENV, **{key: value}))


if __name__ == "__main__":
    unittest.main()
