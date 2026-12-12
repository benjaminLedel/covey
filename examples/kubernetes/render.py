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
    elif key == "RESOLVER_IP":
        addr = ipaddress.ip_address(value)
        if addr.is_loopback or addr.is_multicast or addr.is_unspecified or addr.is_link_local:
            raise ValueError("use the covey-dns Service IP")
    elif len(value) > 253 or not all(
        re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
        for label in value.split(".")
    ):
        raise ValueError(f"invalid or missing {key}")
    return value


def render(stage, env):
    source = Path(__file__).with_name(stage + ".yaml.in").read_text()
    keys = sorted(set(re.findall(r"\$\{([A-Z_]+)\}", source)))
    return Template(source).substitute({key: checked(key, env.get(key, "")) for key in keys})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=["admission", "network", "control", "runner"])
    try:
        print(render(parser.parse_args().stage, os.environ), end="")
    except ValueError as error:
        parser.error(str(error))
