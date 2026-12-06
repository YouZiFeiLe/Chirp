#!/usr/bin/env python3
"""Run Swift API checks with a fresh local Go service and disposable databases."""

import argparse
import json
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile
import time
import urllib.request

from protocol_fixtures import build_go, fixture_env, go_fixture, loopback_port, stop_process, swift_test, write_config


def authorization(work):
    # Use the real application for enrollment, signed reads, challenges and revocation.
    binary = build_go(work, "./cmd/chirp")
    address = f"127.0.0.1:{loopback_port(socket.SOCK_STREAM)}"
    endpoint = "http://" + address
    env = fixture_env(work, CHIRP_LISTEN_ADDR=address, CHIRP_PUBLIC_ORIGIN="https://fixture.test",
                      CHIRP_DATABASE_PATH=str(work / "chirp.db"), CHIRP_ATTACHMENT_PATH=str(work / "attachments"),
                      CHIRP_AUTHORIZATION_DATABASE_PATH=str(work / "authorization.db"),
                      CHIRP_AUTHORIZATION_KEY_FILE=str(work / "seed"), CHIRP_LOG_SERVER_ENABLED="false",
                      LIVEKIT_HTTP_URL="http://127.0.0.1:7880", LIVEKIT_API_KEY="fixture",
                      LIVEKIT_API_SECRET=secrets.token_hex(32))
    public = subprocess.check_output([str(binary), "authorization", "-generate-key", "-key-file", str(work / "seed")],
                                     cwd=work, env=env, text=True).strip()
    http = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with subprocess.Popen([str(binary), "serve"], cwd=work, env=env) as server:
        try:
            for _ in range(100):
                if server.poll() is not None:
                    raise RuntimeError("Go application exited during startup")
                try:
                    for path, status in (("/healthz", 200), ("/authorization/healthz", 204)):
                        with http.open(endpoint + path, timeout=1) as response:
                            if response.status != status:
                                raise RuntimeError(f"{path} returned {response.status}")
                    break
                except OSError:
                    time.sleep(0.05)
            else:
                raise RuntimeError("Application authorization did not become ready")
            swift_test("swiftClientVerifiesApplicationAuthorizationEnrollmentRevocationAndChallenge",
                       {"CHIRP_AUTHORIZATION_TEST_URL": endpoint + "/authorization",
                        "CHIRP_AUTHORIZATION_TEST_KEY": public})
        finally:
            stop_process(server)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("suite", choices=["admission", "attachments", "authorization"])
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="chirp-apple-api-") as directory:
        work = Path(directory)
        if args.suite == "authorization":
            authorization(work)
            return
        binary = build_go(work, "./scripts/api-fixture")
        if args.suite == "admission":
            with go_fixture(binary, work, CHIRP_FIXTURE_ADMISSION="1") as config:
                swift_test("roomPasswordAdmissionIntegration",
                           {"CHIRP_PASSWORD_TEST_URL": config["url"], "CHIRP_PASSWORD_TEST_ROOM": config["room"],
                            "CHIRP_PASSWORD_TEST_PASSWORD": config["password"],
                            "CHIRP_PASSWORD_TEST_LOGIN": json.dumps(config["login"])}, timeout=120)
        else:
            with go_fixture(binary, work, CHIRP_FIXTURE_FEEDBACK="1") as config:
                path = work / "clients.json"
                write_config(path, config)
                swift_test("AttachmentHTTPTests", {"CHIRP_ATTACHMENT_TEST_CONFIG": str(path)})


if __name__ == "__main__":
    main()
