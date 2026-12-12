"""Exercise the examples offline with synthetic image references."""
import unittest
from render import render

ENV = dict(STORAGE_CLASS="example-csi", CONTROL_HOST="covey.example.org",
           INGRESS_CLASS="ingress", RESOLVER_IP="10.96.0.50")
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

    def test_bad_inputs(self):
        for key, value in [("RUNNER_IMAGE", "runner:latest"), ("CONTROL_HOST", "a\ninvalid"),
                           ("RESOLVER_IP", "127.0.0.1"), ("STORAGE_CLASS", "")]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                render("runner", dict(ENV, **{key: value}))


if __name__ == "__main__":
    unittest.main()
