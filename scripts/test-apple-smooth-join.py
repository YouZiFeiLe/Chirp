#!/usr/bin/env python3
"""Three Apple clients using the production admission and MLS protocols against disposable Go, SQLite and LiveKit."""
import argparse
from pathlib import Path
import subprocess
import tempfile

from protocol_fixtures import ROOT, build_go, fixture_env, go_fixture, jwt, local_livekit, write_config

BUILD = ROOT / ".build"


def run_test(kind, path, simulator):
    if kind == "admission":
        test = "smoothRoomJoinAdmissionIntegration"
        variable = "CHIRP_SMOOTH_JOIN_FIXTURE"
        folder, scratch = "Client/apple", "swift-core"
        scheme = ["-project", "Chirp.xcodeproj", "-scheme", "Chirp-iOS"]
        target, derived = "Chirp-iOS-Tests", "DerivedData-ios-sim"
    else:
        test = "smoothJoinKeepsBothPublishedMicrophones"
        variable = "CHIRP_CHAT_TEST_CONFIG"
        folder, scratch = "Client/apple/MediaChecks", "media-checks"
        scheme = ["-scheme", "ChirpMediaChecks-Package"]
        target, derived = "ChirpMediaTests", "voice-sim"

    if simulator:
        env = fixture_env(**{"TEST_RUNNER_" + variable: str(path)})
        subprocess.run(["xcodebuild", *scheme, "-destination", "platform=iOS Simulator,id=" + simulator,
                        "-parallel-testing-enabled", "NO", "-derivedDataPath", str(BUILD / derived),
                        "-clonedSourcePackagesDirPath", str(BUILD / "apple-packages"),
                        "-disableAutomaticPackageResolution", f"-only-testing:{target}/{test}()",
                        "CODE_SIGNING_ALLOWED=NO", "test"], cwd=ROOT / folder, env=env, check=True)
    else:
        subprocess.run(["swift", "test", "--package-path", folder, "--scratch-path", str(BUILD / scratch),
                        "--filter", test], cwd=ROOT, env=fixture_env(**{variable: str(path)}), check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--livekit-server", type=Path, required=True)
    parser.add_argument("--ios-simulator", metavar="UDID")
    parser.add_argument("--only", choices=["admission", "audio"], help="run one half of the integration suite")
    args = parser.parse_args()
    BUILD.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="apple-smooth-join-", dir=BUILD) as tmp:
        work = Path(tmp)
        with local_livekit(args.livekit_server.resolve(strict=True), work, node_ip="127.0.0.1") as media:
            if args.only != "audio":
                binary = build_go(work, "./scripts/api-fixture")
                with go_fixture(binary, work, **media, CHIRP_FIXTURE_MICROPHONE_INTENT="1",
                                CHIRP_FIXTURE_SMOOTH_JOIN="1", CHIRP_FIXTURE_FEEDBACK="1") as config:
                    if "production_guest" not in config:
                        raise RuntimeError("The three-device fixture requires the repository's public demo authorization key")
                    path = work / "clients.json"
                    write_config(path, config)
                    run_test("admission", path, args.ios_simulator)
            if args.only != "admission":
                identities = ("a.login.entry1", "b.login.entry1", "c.login.entry1")
                path = work / "audio.json"
                write_config(path, {
                    "url": "ws://127.0.0.1:" + media["CHIRP_FIXTURE_LIVEKIT_PORT"],
                    "tokens": {i: jwt(i, media["CHIRP_FIXTURE_LIVEKIT_SECRET"], issuer="fixture", lifetime=1800)
                               for i in identities},
                })
                run_test("audio", path, args.ios_simulator)


if __name__ == "__main__":
    main()
