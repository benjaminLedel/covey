"""Render one example stage to stdout. Only non-secret inputs belong here."""
import argparse
import ipaddress
import os
from pathlib import Path
import re
from string import Template


def checked(key, value):
    if key.endswith("_IMAGE"):
        if not re.fullmatch(r"[a-z0-9][a-z0-9._:/-]*@sha256:[a-f0-9]{64}", value):
            raise ValueError(f"{key} must name an image pinned by SHA-256")
    elif key.endswith("_PORT"):
        if not re.fullmatch(r"[1-9][0-9]{0,4}", value) or int(value) > 65535:
            raise ValueError(f"invalid {key}")
    elif key.endswith("_IP"):
        addr = ipaddress.IPv4Address(value)
        if key == "CONTROL_IP" and not addr.is_global:
            raise ValueError("CONTROL_IP must be a public IPv4 address")
        if addr.is_loopback or addr.is_multicast or addr.is_unspecified or addr.is_link_local or addr.is_reserved:
            raise ValueError(f"invalid {key}")
    elif len(value) > 253 or not all(
        re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
        for label in value.split(".")
    ):
        raise ValueError(f"invalid or missing {key}")
    elif key in ("INGRESS_NAMESPACE", "INGRESS_APP") and "." in value:
        raise ValueError(f"expected one DNS label for {key}")
    return value


def api_addresses(env):
    # The single endpoint setting remains valid for existing installations.
    if env.get("API_IPS") and env.get("API_IP"):
        raise ValueError("set either API_IPS or API_IP")
    raw = env.get("API_IPS") or env.get("API_IP", "")
    ips = [checked("API_IP", item.strip()) for item in raw.split(",")]
    if env.get("CONTROL_IP") in ips:
        raise ValueError("CONTROL_IP must not be an API endpoint")
    return ips


def control_rules(env, api):
    rules = []
    for item in env.get("CONTROL_EGRESS", "").split(","):
        host, _, port = item.strip().partition(":")
        checked("DESTINATION_IP", host)
        checked("DESTINATION_PORT", port)
        if host in api or host == env.get("DATABASE_IP"):
            raise ValueError("keep API and database addresses out of CONTROL_EGRESS")
        rules.append(f"  - to:\n    - ipBlock: {{cidr: {host}/32}}\n"
                     f"    ports: [{{protocol: TCP, port: {port}}}]")
    return "\n".join(rules)


def ingress_rule(env):
    if not any(env.get(k) for k in ("INGRESS_NAMESPACE", "INGRESS_APP", "INGRESS_HTTPS_PORT")):
        return ""
    namespace = checked("INGRESS_NAMESPACE", env.get("INGRESS_NAMESPACE", ""))
    app = checked("INGRESS_APP", env.get("INGRESS_APP", ""))
    port = checked("INGRESS_HTTPS_PORT", env.get("INGRESS_HTTPS_PORT", "443"))
    return f"""  - to:
    - namespaceSelector: {{matchLabels: {{kubernetes.io/metadata.name: "{namespace}"}}}}
      podSelector: {{matchLabels: {{app.kubernetes.io/name: "{app}"}}}}
    ports: [{{protocol: TCP, port: {port}}}]"""


def render(stage, env):
    source = Path(__file__).with_name(stage + ".yaml.in").read_text()
    keys = set(re.findall(r"\$\{([A-Z_]+)\}", source))
    values = {}
    if stage in ("network", "runner", "control"):
        api = api_addresses(env)
    if stage == "network":
        values["API_PEERS"] = "\n".join(f"    - ipBlock: {{cidr: {ip}/32}}" for ip in api)
        values["INGRESS_RULE"] = ingress_rule(env)
    if stage == "control":
        values["CONTROL_RULES"] = control_rules(env, api)
    if "NODELOCAL_PEER" in keys:
        values["NODELOCAL_PEER"] = ""
        if env.get("NODELOCAL_DNS_IP"):
            ip = ipaddress.IPv4Address(env["NODELOCAL_DNS_IP"])
            if not ip.is_link_local:
                raise ValueError("expected a link-local IPv4 NodeLocal DNSCache address")
            values["NODELOCAL_PEER"] = f"    - ipBlock: {{cidr: {ip}/32}}"
    for key in sorted(keys - values.keys()):
        values[key] = checked(key, env.get(key, ""))
    return Template(source).substitute(values)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=["admission", "network", "control", "runner"])
    try:
        print(render(parser.parse_args().stage, os.environ), end="")
    except ValueError as error:
        parser.error(str(error))
