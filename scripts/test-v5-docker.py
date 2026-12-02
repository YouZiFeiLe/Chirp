#!/usr/bin/env python3
"""Check isolated app and LiveKit containers with a disposable signing key."""

import base64
import json
from pathlib import Path
import secrets
import subprocess
import tempfile
import time
import urllib.error
import urllib.request

from protocol_fixtures import ROOT, fixture_env

HTTP = urllib.request.build_opener(urllib.request.ProxyHandler({}))
APP = "chirp-server:v5-local"
HELPER = "golang:1.27.4-alpine3.24"


def run(*args, check=True):
    # Compose gives inherited variables precedence over --env-file.
    return subprocess.run(args, cwd=ROOT, env=fixture_env(), text=True, capture_output=True, check=check)


def prepare_key(volume, folder):
    # Generate the seed inside the disposable volume. Only public data leaves it.
    tool = ["docker", "run", "--rm", "--platform", "linux/amd64", "--network", "none",
            "--read-only", "--cap-drop", "ALL", "--security-opt", "no-new-privileges"]
    mount = f"type=volume,src={volume},dst=/run/secrets"
    public = run(*tool, "--mount", mount, APP, "authorization", "-generate-key").stdout.strip()
    assert len(base64.b64decode(public, validate=True)) == 32
    pin = folder / "trust.json"
    pin.write_text(json.dumps({"public_key": public}))
    pin.chmod(0o644)
    verify = [*tool, "--mount", mount + ",readonly",
              "--mount", f"type=bind,src={pin},dst=/trust.json,readonly", APP, "authorization"]
    assert json.loads(run(*verify, "-export-trust").stdout) == {"public_key": public}
    run(*verify, "-verify-trust", "/trust.json")
    for invalid in ({}, {"public_key": base64.b64encode(secrets.token_bytes(32)).decode()}):
        pin.write_text(json.dumps(invalid))
        assert run(*verify, "-verify-trust", "/trust.json", check=False).returncode != 0
    return public


def inspect_services(compose, folder):
    for service, uid in (("app", "65532:65532"), ("livekit", "65534:65534")):
        identifier = run(*compose, "ps", "-q", service).stdout.strip()
        info = json.loads(run("docker", "inspect", identifier).stdout)[0]
        host = info["HostConfig"]
        assert host["ReadonlyRootfs"] and host["CapDrop"] == ["ALL"]
        assert "no-new-privileges:true" in host["SecurityOpt"]
        assert info["Config"]["User"] == uid
        mounts = {m["Destination"]: m for m in info["Mounts"]}
        assert "/var/run/docker.sock" not in mounts
        if service == "app":
            assert not mounts["/run/secrets"]["RW"]
            assert run("docker", "exec", identifier, "/bin/sh", "-c", "true", check=False).returncode != 0
            marker = folder / "marker"
            marker.write_text("test")
            assert run("docker", "cp", str(marker), identifier + ":/tamper-test", check=False).returncode != 0


def check_snapshot(endpoint, origin, root):
    nonce = base64.b64encode(secrets.token_bytes(32)).decode()
    body = json.dumps({"origin": origin, "nonce": nonce, "roots": [root]}).encode()
    request = urllib.request.Request(endpoint + "/authorization/v5/snapshot", data=body,
                                     headers={"Content-Type": "application/json"})
    with HTTP.open(request, timeout=5) as response:
        envelope = json.load(response)
    assert set(envelope) == {"payload", "signature"}
    snapshot = json.loads(base64.b64decode(envelope["payload"], validate=True))
    assert snapshot["origin"] == origin and snapshot["nonce"] == nonce


def app_endpoint(compose):
    # Compose can allocate a new loopback port after a restart.
    return "http://" + run(*compose, "port", "app", "18115").stdout.strip()


def main():
    origin = "https://independent-deployment.test:443"
    name = "chirp-v5-check-" + secrets.token_hex(6)
    volumes = {kind: name + "-" + kind for kind in ("app", "log", "authorization", "keys")}
    with tempfile.TemporaryDirectory(prefix="chirp-v5-docker-") as directory:
        folder = Path(directory)
        env = folder / "env"
        env.write_text(f"LIVEKIT_API_SECRET={secrets.token_hex(32)}\nCHIRP_IMAGE={APP}\nCHIRP_PUBLIC_ORIGIN={origin}\n")
        config = folder / "livekit.yaml"
        config.write_text("port: 7880\nrtc:\n  udp_port: 7882\n  use_external_ip: false\n"
                          "  enable_loopback_candidate: true\nlogging:\n  level: error\n")
        config.chmod(0o644)
        override = folder / "override.yaml"
        override.write_text(f'''services:
  app:
    secrets: !reset []
    volumes: !override
      - {volumes['app']}:/data
      - {volumes['log']}:/app/log
      - {volumes['authorization']}:/authorization
      - {volumes['keys']}:/run/secrets:ro
    ports: !override ["127.0.0.1::18115"]
  livekit:
    volumes: !override ["{config.as_posix()}:/etc/livekit.yaml:ro"]
    ports: !override ["127.0.0.1::7880", "127.0.0.1::7882/udp"]
volumes:
'''+''.join(f'  {volume}:\n    external: true\n' for volume in volumes.values()))
        compose = ["docker", "compose", "--project-name", name, "--env-file", str(env),
                   "-f", str(ROOT / "deploy/compose.yaml"), "-f", str(override)]
        try:
            for volume in volumes.values():
                run("docker", "volume", "create", volume)
                run("docker", "run", "--rm", "--platform", "linux/amd64", "--network", "none",
                    "--mount", f"type=volume,src={volume},dst=/setup", HELPER, "sh", "-c",
                    "chown 65532:65532 /setup && chmod 700 /setup")
            public = prepare_key(volumes["keys"], folder)
            run(*compose, "config", "--quiet")
            up = [*compose, "up", "-d", "--no-build", "--wait", "--wait-timeout", "90"]
            run(*up)
            inspect_services(compose, folder)
            endpoint = app_endpoint(compose)
            for path, status in (("/healthz", 200), ("/authorization/healthz", 204)):
                with HTTP.open(endpoint + path, timeout=5) as response:
                    assert response.status == status
            check_snapshot(endpoint, origin, public)
            run(*compose, "restart", "app")
            endpoint = app_endpoint(compose)
            for _ in range(100):
                try:
                    check_snapshot(endpoint, origin, public)
                    break
                except OSError:
                    time.sleep(0.1)
            else:
                raise RuntimeError("Authorization did not return after app restart")

            next_origin = "https://another-deployment.test:8443"
            env.write_text(env.read_text().replace(origin, next_origin))
            run(*up, "app")
            endpoint = app_endpoint(compose)
            check_snapshot(endpoint, next_origin, public)
            try:
                check_snapshot(endpoint, origin, public)
            except urllib.error.HTTPError as error:
                assert error.code == 400
            else:
                raise AssertionError("The app accepted a request for the old origin")
            print("Passed container isolation, key checks, restart and origin change.")
        finally:
            result = run(*compose, "down", "--remove-orphans", check=False)
            if result.returncode:
                print(result.stderr)
            for volume in volumes.values():
                run("docker", "volume", "rm", volume, check=False)


if __name__ == "__main__":
    main()
