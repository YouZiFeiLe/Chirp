#!/usr/bin/env python3
"""Three Apple clients using the production admission and MLS protocols against disposable Go, SQLite and LiveKit."""
import argparse
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--livekit-server", type=Path, required=True)
    parser.add_argument("--ios-simulator", metavar="UDID")
    parser.add_argument("--only", choices=["admission", "audio"], help="run one half of the integration suite")
    args = parser.parse_args()
    build = ROOT / ".build"
    build.mkdir(exist_ok=True)
    helpers = runpy.run_path(str(ROOT / "scripts/test-android-protocol.py"))
    fixture = build / "attachment-fixture"
    subprocess.run(["sh", "scripts/go.sh", "build", "-o", str(fixture), "./scripts/attachment-fixture"], cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory(prefix="apple-smooth-join-", dir=build) as tmp:
        work = Path(tmp)
        with helpers["local_livekit"](args.livekit_server.resolve(), work, node_ip="127.0.0.1") as media:
            env = dict(os.environ, **media, CHIRP_FIXTURE_MICROPHONE_INTENT="1", CHIRP_FIXTURE_SMOOTH_JOIN="1")
            with subprocess.Popen([str(fixture)], cwd=ROOT, env=env, stdout=subprocess.PIPE, text=True) as server:
                try:
                    cfg = json.loads(server.stdout.readline())
                    if "production_guest" not in cfg:
                        raise RuntimeError("The three-device fixture requires the repository's public demo authorization key")
                    path = work / "clients.json"
                    path.touch(mode=0o600)
                    path.write_text(json.dumps(cfg))
                    jwt = runpy.run_path(str(ROOT / "scripts/test-chat.py"))["jwt"]
                    audio = work / "audio.json"
                    for kind, folder, scratch, variable, settings, test in [
                        ("admission", "Client/apple", "swift-core", "CHIRP_SMOOTH_JOIN_FIXTURE", path, "smoothRoomJoinAdmissionIntegration"),
                        ("audio", "Client/apple/MediaChecks", "media-checks", "CHIRP_CHAT_TEST_CONFIG", audio, "smoothJoinKeepsBothPublishedMicrophones")
                    ]:
                        if args.only and args.only != kind:
                            continue
                        if kind == "audio":
                            ids = ["a.login.entry1", "b.login.entry1", "c.login.entry1"]
                            audio.touch(mode=0o600)
                            audio.write_text(json.dumps({"url": "ws://127.0.0.1:" + media["CHIRP_FIXTURE_LIVEKIT_PORT"],
                                "tokens": {i: jwt(i, media["CHIRP_FIXTURE_LIVEKIT_SECRET"], issuer="fixture", lifetime=1800) for i in ids}}))
                        if args.ios_simulator:
                            env["TEST_RUNNER_" + variable] = str(settings)
                            project = ["-project", "Chirp.xcodeproj", "-scheme", "Chirp-iOS"] if kind == "admission" else ["-scheme", "ChirpMediaChecks-Package"]
                            target = "Chirp-iOS-Tests" if kind == "admission" else "ChirpMediaTests"
                            derived = build / ("DerivedData-ios-sim" if kind == "admission" else "voice-sim")
                            subprocess.run(["xcodebuild", *project, "-destination", "platform=iOS Simulator,id=" + args.ios_simulator,
                                "-parallel-testing-enabled", "NO", "-derivedDataPath", str(derived), "-clonedSourcePackagesDirPath", str(build / "apple-packages"),
                                "-disableAutomaticPackageResolution", f"-only-testing:{target}/{test}()", "CODE_SIGNING_ALLOWED=NO", "test"], cwd=ROOT / folder, env=env, check=True)
                        else:
                            env[variable] = str(settings)
                            subprocess.run(["swift", "test", "--package-path", folder, "--scratch-path", str(build / scratch),
                                            "--filter", test], cwd=ROOT, env=env, check=True)
                finally:
                    helpers["stop_process"](server)


if __name__ == "__main__":
    main()
