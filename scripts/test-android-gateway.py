#!/usr/bin/env python3
"""Run GatewayIntegrationTest on a dedicated running emulator with both debug APKs installed.

Example: python -B scripts/test-android-gateway.py --serial emulator-5554
Add --livekit <local livekit-server executable> for two real WebRTC connections.
Use --silent-frames as well to publish and stop two short streams of generated silence.
Add --rotation to keep the first publication live through two scheduled key changes.
Add --peer-exit to withdraw the sender during a third publication.
Add --telecom to exercise the foreground call service and notification on a disposable phone emulator.
Use --peer-serial and --windows-peer together for a mixed room without an SFU.
The emulators exchange synthetic encrypted Opus via the test channel, with controlled loss and reordering.
LiveKit needs ACCESS_LOCAL_NETWORK on API 37+. Keep RECORD_AUDIO denied for synthetic tests.
--recording is a separate opt-in AudioRecord test. Only use a disposable emulator with
host microphone input disabled and RECORD_AUDIO already granted. It turns the screen off.
--recording-rotation runs the separate two-member scheduled AudioRecord test under the same restrictions.
Add --signal or --signal vowels for generated input. --member-changes covers a third account joining and leaving.
--recording-pair instead uses --signal with a second, microphone-denied --peer-serial and a local SFU.
The caller owns the emulator lifecycle. No Gradle, app installation, or external services.
"""

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
import importlib.util
import os
from pathlib import Path
import queue
import re
import secrets
import shutil
import socket
import subprocess
import tempfile
import threading
import time
from urllib.parse import parse_qs, urlsplit

from protocol_fixtures import ROOT, fixture_env, local_livekit, loopback_port, stop_process

APP = "cn.youzifeile.chirp.android"
RUNNER = APP + ".test/androidx.test.runner.AndroidJUnitRunner"
CLASS = "cn.youzifeile.chirp.data.GatewayIntegrationTest"


def build_gateway(work, livekit_port=None):
    # Reuse exactly the JVM suite's two-target SFU overlay, but never overwrite its binary.
    spec = importlib.util.spec_from_file_location("android_protocol", Path(__file__).with_name("test-android-protocol.py"))
    suite = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(suite)
    suite.OUT = work
    # Require the installed Go toolchain and cached modules matching the repository's go.sum.
    env = fixture_env(work, GOTOOLCHAIN="local", GOPROXY="off", GONOPROXY="none", GOSUMDB="off",
                      GOENV="off", GOWORK="off", GOFLAGS="-mod=readonly -buildvcs=false")
    suite.run = lambda *cmd: subprocess.run(cmd, cwd=ROOT, check=True, env=env, timeout=240)
    return suite.gateway(livekit_port=livekit_port)


def test_issuer(runtime):
    # This directory was created empty, exclusively for the disposable Go process.
    # Match authorization.Init's single random pair. Never take a key path from the
    # caller, the environment, the emulator, or the server's output.
    sites = [p for p in runtime.iterdir() if re.fullmatch(r"chirp-android-test-[0-9]+", p.name)]
    if len(sites) != 1:
        raise RuntimeError("Expected one fresh gateway fixture")
    path = sites[0] / "keys" / "livekit.keys"
    if path.resolve(strict=True) != path or not path.is_file() or path.stat().st_nlink != 1:
        raise RuntimeError("Unexpected fixture key location")
    with path.open("rb") as source:
        match = re.fullmatch(rb'"([A-Za-z0-9_-]{32})": "([A-Za-z0-9_-]{64})"\n', source.read(104))
    if not match:
        raise RuntimeError("Unexpected fixture issuer format")
    return match[1].decode("ascii"), match[2].decode("ascii")


def output(process):
    # Windows select() does not support subprocess pipes. Bound both startup and instrumentation.
    lines = queue.Queue()

    def read():
        try:
            for line in process.stdout:
                lines.put(line.rstrip())
        finally:
            lines.put(None)

    threading.Thread(target=read, daemon=True).start()
    return lines


def line(lines, timeout):
    try:
        return lines.get(timeout=max(0, timeout))
    except queue.Empty:
        raise TimeoutError("Timed out waiting for the local gateway or instrumentation") from None


@contextmanager
def gateway(work, livekit=None):
    media_port = loopback_port(socket.SOCK_STREAM) if livekit else None
    binary = build_gateway(work, media_port)
    runtime = work.resolve(strict=True) / "runtime"
    runtime.mkdir(mode=0o700)
    with subprocess.Popen([binary], cwd=runtime, env=fixture_env(runtime), stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, encoding="utf-8") as child:
        try:
            lines = output(child)
            invite, cert = line(lines, 30), line(lines, 10)
            if not invite or not cert or not invite.startswith("chirp://connect?"):
                raise RuntimeError("Missing fixture invitation or certificate")
            fields = parse_qs(urlsplit(invite).query, strict_parsing=True)
            origin, = fields["origin"]
            port = urlsplit(origin).port
            if fields["v"] != ["6"] or not port or port < 1024 or origin != f"https://127.0.0.1:{port}":
                raise RuntimeError("Expected a loopback V6 fixture")

            def bootstrap(receipt):
                if not re.fullmatch(r"[0-9a-f]{64} [0-9a-f]{96}", receipt):
                    raise RuntimeError("Invalid fixture receipt")
                child.stdin.write(receipt + "\n")
                child.stdin.flush()
                if line(lines, 10) != "approved":
                    raise RuntimeError("Local gateway did not approve the fixture account")

            issuer = test_issuer(runtime) if livekit else None
            with local_livekit(livekit, work, node_ip="10.0.2.2", port=media_port, issuer=issuer):
                yield f"tcp:{port}", invite, base64.b64decode(cert, validate=True), bootstrap
        finally:
            # EOF lets Go close the HTTP server and SQLite and erase its temporary files.
            try:
                child.stdin.close()
                child.wait(timeout=5)
            except (BrokenPipeError, subprocess.TimeoutExpired):
                stop_process(child)


def encoded(data):
    return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


def diagnostic(status):
    # SDK exception messages can include signalling data. Show the relevant source
    # locations and the test's bounded counters without copying exception text.
    frame = re.fullmatch(
        r"\s*at ((?:cn\.youzifeile\.chirp|io\.livekit\.android|livekit\.org\.webrtc)\."
        r"[\w.$<>-]+\([\w.-]+\.(?:java|kt):\d+\))", status, re.ASCII)
    if frame:
        return frame[1]
    cause = re.fullmatch(
        r"(?:INSTRUMENTATION_STATUS: stack=|Caused by: )((?:[\w$]+\.)+[\w$]*(?:Exception|Error|Failure|Throwable))"
        r"(?:: (.*))?", status, re.ASCII)
    if cause:
        detail = cause[2] or ""
        if re.fullmatch(r"Output capture (?:[a-z]{1,12}=(?:true|false) ){8}age=-?[0-9]{1,8}", detail):
            return detail
        if re.fullmatch(r"Background capture elapsed=\d{1,8} checks=\d{1,6} changes=\d{1,3}"
                        r"(?: [a-z]{1,8}=(?:true|false)){4} age=-?\d{1,9} source=[a-zA-Z]{1,24}"
                        r" code=(?:[A-Z_0-9]{1,48}|null) error=(?:[A-Z_0-9]{1,48}|null)", detail):
            return detail
        if re.fullmatch(r"Call failed during [a-z-]{1,24}: (?:[A-Z_0-9]{1,48}|null)", detail):
            return detail
        if re.fullmatch(r"Capture interrupted tx=(?:[A-Z_0-9]{1,48}|null) rx=(?:[A-Z_0-9]{1,48}|null)"
                        r"(?: [a-z]{1,12}=(?:true|false)){8} missed=[0-3]", detail):
            return detail
        if re.fullmatch(r"Capture pair timeout (?:[a-z]{1,12}=(?:true|false|null|\d{1,10}) ){10}"
                        r"reason=(?:[A-Z_]{1,40}|null)", detail):
            return detail
        if re.fullmatch(r"Room interruption source=[a-zA-Z]{1,24} first=(?:[A-Z_0-9]{1,48}|null) "
                        r"shown=(?:[A-Z_0-9]{1,48}|null)", detail):
            return detail
        if re.fullmatch(r"Telecom ticket missing \(live=(?:true|false), wanted=(?:true|false), "
                        r"held=(?:true|false), muted=(?:true|false), routes=\d{1,3}, "
                        r"changing=(?:true|false), unavailable=(?:true|false)\)", detail):
            return detail
        if re.fullmatch(r"Silent RTP timeout \(PCM=\d+, encrypted=(?:true|false), (?:no remote track|"
                        r"subscribed=(?:true|false), playable=(?:true|false), packets=(?:null|\d+), "
                        r"decrypted=(?:true|false))\)", detail):
            return detail
        return cause[1]
    if status.startswith(("INSTRUMENTATION_FAILED", "INSTRUMENTATION_RESULT: shortMsg=")):
        return "Android instrumentation failed"


def instrument(adb, env, invite, cert, bootstrap, *, media=False, frames=False, peer_exit=False, rotation=False,
               telecom=False, recording=False, recording_rotation=False, signal=None, trio=None, nonce=None,
               mixed=False, late_listener=False, background=None, pair=False, members=False, telecom_only=False,
               recording_rejoin=False):
    nonce = nonce or secrets.token_hex(16)
    marker = "INSTRUMENTATION_STATUS: chirp=" + nonce + " "
    steps = ["bootstrap", "accounts", "profile", "solo", "unverified-pair", "unverified-trio", "rebuild"]
    arguments = []
    if media:
        arguments.extend(["-e", "chirpMedia", "1"])
        steps.append("livekit-connected")
    steps.extend(["chat", "files", "photo"])
    if rotation:
        arguments.extend(["-e", "chirpRotation", "1"])
        steps.extend(["livekit-rotation", "livekit-rotation"])
    if frames:
        arguments.extend(["-e", "chirpFrames", "1"])
        steps.append("livekit-frames")
    if peer_exit:
        arguments.extend(["-e", "chirpPeerExit", "1"])
        steps.append("livekit-peer-exit")
    if media:
        steps.append("livekit-disconnected")
    if frames:
        steps.append("livekit-reverse")
    steps.extend(["paired", "warning", "sas-visitor-left", "security-1-of-3", "security-2-of-3", "security-3-of-3",
                  "sas-mismatch", "sas-restored", "password-room"])
    if telecom:
        arguments.extend(["-e", "chirpTelecom", "1"])
        steps.extend(["telecom-routes", "telecom-rejoin", "rejoin-check", "rejoin-signal", "telecom-release"])
    steps.append("device-paired")
    if telecom_only:
        steps = ["bootstrap", "telecom-routes", "telecom-rejoin", "rejoin-check", "rejoin-signal", "telecom-release"]
        arguments = ["-e", "chirpMedia", "1", "-e", "chirpTelecomOnly", "1"]
    if recording:
        steps = ["bootstrap", "accounts", "recording-live", "capture-route", "recording-rebuild", "recording-muted",
                 "rejoin-protected", "recording-manual", "recording-locked"]
        arguments = ["-e", "chirpRecording", "1"]
    if recording_rejoin:
        steps = ["bootstrap", "auto-live", "auto-lease", "auto-muted", "auto-login", "auto-login-open",
                 "auto-startup", "auto-budget", "auto-cancel", "auto-refused", "auto-user",
                 "auto-kick", "auto-permit-denied", "auto-absent", "auto-denied", "auto-stale", "auto-cues", "auto-command",
                 "auto-command-cancel"]
        arguments = ["-e", "chirpRecording", "1", "-e", "chirpRecordingRejoin", "1"]
    if background:
        steps = ["bootstrap", "accounts", "recording-live", "capture-background", "capture-background",
                 "capture-background"]
        arguments = ["-e", "chirpRecording", "1", "-e", "chirpBackground", background]
    if recording_rotation:
        steps = ["bootstrap", "accounts", "recording-live", "recording-pair", "capture-boundary",
                 "capture-frames", *(["capture-quality"] if signal else []),
                 "capture-output", "capture-switches", "capture-delivery", "recording-rotation"]
        arguments = ["-e", "chirpRecordingRotation", "1"]
        if signal:
            arguments.extend(["-e", "chirpSignal", signal])
            if late_listener:
                arguments.extend(["-e", "chirpLateListener", "1"])
            if members:
                arguments.extend(["-e", "chirpMembers", "1"])
                steps = ["bootstrap", "accounts", "recording-live", "recording-pair",
                         "capture-joined", "capture-trio", "capture-removed", "recording-rotation"]
    if trio:
        steps = ["bootstrap", "trio"] if trio.startswith("A-") else ["trio"]
        arguments = ["-e", "chirpTrio", trio]
    if mixed:
        steps = ["bootstrap", "recording-live", "mixed-pair", *(["mixed-window"] * 6), "mixed-ended"]
        arguments = ["-e", "chirpMixed", trio]
    if pair:
        steps = (["bootstrap", "recording-live", "capture-pair-tx", "capture-pair-sending", "capture-route"] if trio.startswith("A-") else
                 ["capture-pair-rx", "capture-pair-switch", "capture-pair-route", "capture-pair-paused",
                  "capture-pair-downlink"])
        steps.append("pair-ended")
        arguments = ["-e", "chirpPair", trio, "-e", "chirpSignal", signal]
    steps.append("complete")
    command = [*adb, "shell", "am", "instrument", "-w", "-r", "-e", "class", CLASS,
               "-e", "chirpRun", nonce, "-e", "chirpInvite", encoded(invite.encode("ascii")),
               "-e", "chirpCert", encoded(cert), *arguments, RUNNER]
    success = finished = False
    with subprocess.Popen(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          encoding="utf-8", errors="replace") as test:
        try:
            lines = output(test)
            deadline = time.monotonic() + (480 if mixed else 340 if background else 320 if rotation or pair else 230)
            while (status := line(lines, deadline - time.monotonic())) is not None:
                if status.startswith(marker):
                    step, _, payload = status.removeprefix(marker).partition(" ")
                    if not steps or steps.pop(0) != step:
                        raise RuntimeError("Unexpected fixture progress")
                    if step == "bootstrap":
                        bootstrap(payload)
                    if step == "warning":
                        match = re.fullmatch(r"pcm=(\d+) release=(\d+) permit=(\d+) frame=(\d+)", payload)
                        if not match:
                            raise RuntimeError("Expected relative warning times")
                        pcm, release, permit, frame = map(int, match.groups())
                        if not (pcm <= release <= 300 and max(permit, release) <= frame):
                            raise RuntimeError("Warning or permit out of order")
                        print("PASS", step, payload, "ms", flush=True)
                    elif step == "telecom-routes":
                        if payload not in ("speaker-only", "switched"):
                            raise RuntimeError("Expected the emulator output test result")
                        print("PASS", step, payload, flush=True)
                    elif step == "mixed-window":
                        if not re.fullmatch(r"phase=[1-6] views=\d+ local=[1-4] remote=[1-4] txMs=-?\d+ rxMs=-?\d+ "
                                            r"leaseMs=\d+ proofMs=\d+ echoMs=-?\d+", payload):
                            raise RuntimeError("Invalid mixed observations")
                        print("OBS", step, payload, flush=True)
                    elif step.startswith(("capture-", "rejoin-")):
                        fields = {
                            "rejoin-check": "localMs unknownMs confirmMs readyMs",
                            "rejoin-signal": "localMs unknownMs confirmMs readyMs",
                            "rejoin-protected": "localMs releasedMs readyMs manualWaitMs firstMs upMs",
                            "capture-background": "preset elapsedMs sinceRotationMs changes checks maxWaitMs maxAgeMs locked muted saver",
                            "capture-route": "heldMs accepted blocked",
                            "capture-pair-tx": "arriveMs fenceUs lastMs firstMs upMs gapMs zeroFrames signalMinRms views",
                            "capture-pair-sending": "sent",
                            "capture-pair-paused": "tail held fresh same",
                            "capture-pair-downlink": "paused resumed observedGapMs decodedPairs decoded100 decodedMaxUs "
                                                     "decodedMissing writtenPairs written100 writtenMaxUs writtenMissing",
                            "capture-pair-rx": "arriveMs lastMs firstMs gapMs decodedUs writtenUs views",
                            "capture-pair-switch": "decodedPairs decoded100 decodedMaxUs decodedMissing "
                                                   "writtenPairs written100 writtenMaxUs writtenMissing",
                            "capture-pair-route": "decodedPairs decoded100 decodedMaxUs decodedMissing "
                                                  "writtenPairs written100 writtenMaxUs writtenMissing",
                            **dict.fromkeys(("capture-joined", "capture-trio", "capture-removed"),
                                            "continuous restart changedReceiver arrivedMs readyMs encryptedMs receivedMs gapMs "
                                            "decodedPairs decoded100 decodedMaxUs decodedMissing "
                                            "writtenPairs written100 writtenMaxUs writtenMissing"),
                            "capture-boundary": "rate baseGapUs readGapUs baseFrames zeroFrames cursor head drained "
                                                "decisionUs released stampUs resets discards restart",
                            "capture-frames": "between armUs fenceUs crossedUs missed pauseUs drainUs dispatchUs "
                                              "checkUs rebindUs resumeUs freshUs txMs rxMs decodedMs outputMs "
                                              "txGapMs rxGapMs",
                            "capture-quality": "vowels signalMinRms baseInputDb preInputDb postInputDb baseLowWindows "
                                               "cutLowWindows baseLowRun cutLowRun minDecodedMs edgeLost "
                                               "edgeDiscarded edgeEvents prePlc postPlc cutLost cutDiscarded "
                                               "cutEvents baseLost baseDiscarded baseEvents",
                            "capture-output": "baseP50 baseP95 baseMax cutP50 cutP95 cutMax baseZeros cutZeros "
                                              "baseMinDb cutMinDb steadyMinDb preMinDb postMinDb inputMinDb minMs "
                                              "baseMinRms cutMinRms priorMinRms afterMinRms steadyMinRms edgePlc "
                                              "baseUnderruns underruns basePlc plc",
                            "capture-delivery": "continuous txArriveMs rxArriveMs txLastMs txFirstMs upMs rxLastMs rxFirstMs decodedMs writtenMs "
                                                "decodedPairs decoded100 decodedMaxUs decodedMissing "
                                                "writtenPairs written100 writtenMaxUs writtenMissing",
                            "capture-switches": "txViews rxViews txFirstPermit rxFirstPermit skewMs arriveSkewMs "
                                                "txQueueMs rxQueueMs txInstallUs rxInstallUs txViewUs rxViewUs",
                        }[step].split()
                        if not re.fullmatch(" ".join(key + r"=-?\d{1,10}" for key in fields), payload):
                            raise RuntimeError("Missing bounded capture observations")
                        if step == "capture-background" and not payload.startswith(f"preset={0 if background == 'rnnoise' else 2} "):
                            raise RuntimeError("Unexpected recording preset")
                        if step == "capture-quality" and not payload.startswith(f"vowels={int(signal == 'vowels')} "):
                            raise RuntimeError("Unexpected synthetic signal")
                        print("OBS", step, payload, flush=True)
                    else:
                        print("PASS", step, flush=True)
                elif status == "INSTRUMENTATION_STATUS_CODE: 0":
                    success = True
                elif status == "INSTRUMENTATION_CODE: -1":
                    finished = True
                elif trace := diagnostic(status):
                    print(trace, flush=True)
            if test.wait(timeout=5) or steps or not success or not finished:
                raise RuntimeError("Gateway instrumentation failed or skipped")
        finally:
            if test.poll() is None:
                stop_process(test)
                subprocess.run([*adb, "shell", "am", "force-stop", APP], env=env, timeout=10, check=True)


class ComparisonChannel:
    """Private, bounded test pipe. Never print the receipt, invitation, or SAS."""
    def __init__(self, stream):
        self.stream = stream

    def send(self, value):
        self.stream.write(value.encode("ascii") + b"\n")
        self.stream.flush()

    def read(self):
        value = self.stream.readline(256)
        if not value.endswith(b"\n"):
            raise RuntimeError("Incomplete mixed-room test message")
        return value[:-1].decode("ascii")

    def expect(self, step):
        if self.read() != step:
            raise RuntimeError(f"Expected mixed-room step {step}")


def recording_pair(publisher, listener):
    # Only these private, short-lived channels carry approval and round IDs.
    # Neither process receives the other device's timestamps.
    publisher.expect("register")
    listener.send("start")
    publisher.send(listener.read())
    publisher.expect("approved")
    listener.send("approved")
    listener.expect("listening")
    publisher.send("listening")
    for stage in ("ready", "switched", "routed", "paused", "delivered", "muted", "reopened", "lost", "restored"):
        left, right = publisher.read(), listener.read()
        if left != right or not left.startswith(stage + " ") or len(left) == len(stage) + 1:
            raise RuntimeError(f"Android audio pair did not agree at {stage}")
        publisher.send(stage)
        listener.send(stage)
        print("PASS pair", stage, flush=True)


def mixed_room(work, devices, env, executable, invite, cert, bootstrap, *, mixed=False, pair_signal=None):
    with ThreadPoolExecutor(2) as workers, ExitStack() as stack:
        channels, tests = [], []
        server = stack.enter_context(socket.socket())
        server.bind(("127.0.0.1", 0))
        server.listen(2)
        server.settimeout(30)
        port = server.getsockname()[1]
        for role, adb in zip("AB", devices):
            forward = f"tcp:{port}"
            subprocess.run([*adb, "reverse", "--no-rebind", forward, forward], env=env, timeout=15, check=True)
            stack.callback(subprocess.run, [*adb, "reverse", "--remove", forward], env=env, timeout=15, check=True)
            nonce = secrets.token_hex(16)
            tests.append(workers.submit(instrument, adb, env, invite, cert, bootstrap, trio=f"{role}-{port}", nonce=nonce,
                                        mixed=mixed, pair=bool(pair_signal), signal=pair_signal))
            client = stack.enter_context(server.accept()[0])
            client.settimeout(100 if pair_signal else 30)
            channel = ComparisonChannel(stack.enter_context(client.makefile("rwb")))
            channel.expect(nonce)
            channels.append(channel)
        channels[0].send("start")
        if pair_signal:
            recording_pair(*channels)
            for test in tests:
                test.result()
            return
        spec = importlib.util.spec_from_file_location("windows_peer", ROOT / "Client/android/host-tests/windows_peer.py")
        windows = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(windows)
        # No user vault or system trust changes. Only the existing Go test child accepts this CA.
        settings = fixture_env(work, CHIRP_TEST_ROOM_CERT=cert.hex(), CHIRP_TEST_ROOM_MEDIA="livekit" if mixed else "none")
        with subprocess.Popen([executable, "-test.run=^TestWindowsProtocolProcesses$"], env=settings,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, encoding="utf-8") as child:
            try:
                messages = output(child)
                drive = windows.mixed_recording if mixed else windows.trio
                drive(windows.Peer(child, lambda: line(messages, 30)), invite, *channels)
                child.stdin.close()
                if child.wait(timeout=10):
                    raise RuntimeError("Windows protocol test failed")
            finally:
                if child.poll() is None:
                    stop_process(child)
        for test in tests:
            test.result()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--adb-port", type=int, default=5037, help="ADB port for the isolated emulator server")
    parser.add_argument("--serial", required=True, help="Dedicated emulator serial, e.g. emulator-5554")
    parser.add_argument("--peer-serial", help="Second disposable emulator for the mixed room or Android recording pair")
    parser.add_argument("--windows-peer", type=Path, help="Windows protocol test executable for the mixed room")
    parser.add_argument("--livekit", type=Path, help="Run a local LiveKit server for the selected emulator fixture")
    parser.add_argument("--silent-frames", action="store_true",
                        help="With --livekit, send generated silent Opus frames both ways on successive admissions")
    parser.add_argument("--rotation", action="store_true",
                        help="With --silent-frames, verify continuous publication across two scheduled rotations")
    parser.add_argument("--peer-exit", action="store_true",
                        help="With --silent-frames, also verify withdrawal and media cleanup during publication")
    parser.add_argument("--telecom", action="store_true",
                        help="With --livekit, verify phone routes, notifications and rapid rejoining on a disposable emulator")
    parser.add_argument("--telecom-only", action="store_true",
                        help="Only exercise Telecom, room stream loss, lost receipts and rejoining on a disposable emulator")
    capture = parser.add_mutually_exclusive_group()
    capture.add_argument("--recording", action="store_true",
                        help="Separate AudioRecord test, with --livekit only. Use a blank emulator without host audio.")
    capture.add_argument("--recording-rejoin", action="store_true",
                        help="Bounded room recovery and interrupted microphone publication. Same isolation as --recording.")
    capture.add_argument("--recording-background", choices=["rnnoise", "echo"],
                         help="Real background, lock and rotation windows on the same isolated AudioRecord fixture.")
    capture.add_argument("--recording-rotation", action="store_true",
                         help="Scheduled AudioRecord handoff with a listen-only peer. Same isolation as --recording.")
    capture.add_argument("--recording-pair", action="store_true",
                         help="Use two isolated AVDs, one with capture granted and a receive-only peer with it denied")
    capture.add_argument("--mixed-recording-rotation", action="store_true",
                         help="Use Test-RoomMedia.ps1 -Case Mixed with one dedicated AVD and its loopback Windows build")
    parser.add_argument("--member-changes", action="store_true",
                        help="With --recording-rotation --signal, test join, three-member rotation, then removal")
    parser.add_argument("--late-listener", action="store_true",
                        help="Delay ordered rotation delivery to the listener by 40 ms during a synthetic signal test")
    parser.add_argument("--signal", nargs="?", const="harmonics", choices=["harmonics", "vowels"],
                        help="Replace the input with harmonics or synthetic vowels during --recording-rotation or --recording-pair")
    args = parser.parse_args()
    if args.member_changes and (not args.recording_rotation or not args.signal or args.late_listener):
        parser.error("--member-changes requires --recording-rotation --signal without --late-listener")
    if args.late_listener and not args.signal:
        parser.error("--late-listener requires --signal")
    if args.signal and not (args.recording_rotation or args.recording_pair):
        parser.error("--signal requires --recording-rotation or --recording-pair")
    if not re.fullmatch(r"emulator-[0-9]{4,5}", args.serial):
        parser.error("An explicit emulator serial is required")
    if args.recording_pair:
        if (not re.fullmatch(r"emulator-[0-9]{4,5}", args.peer_serial or "") or args.peer_serial == args.serial
                or args.windows_peer or not args.signal or args.late_listener):
            parser.error("Use two different emulators with --recording-pair --signal and no Windows peer")
    elif args.mixed_recording_rotation:
        if (args.peer_serial or os.name != "nt" or not args.windows_peer or args.windows_peer.name != "P11.media.test.exe"
                or not args.windows_peer.is_file() or not args.windows_peer.with_name("chirp_mls_native.dll").is_file()):
            parser.error("Use the single-emulator Test-RoomMedia.ps1 -Case Mixed fixture")
    elif args.peer_serial is not None or args.windows_peer is not None:
        if (not re.fullmatch(r"emulator-[0-9]{4,5}", args.peer_serial or "") or args.peer_serial == args.serial
                or args.livekit or os.name != "nt" or not args.windows_peer
                or not args.windows_peer.name.lower().endswith(".test.exe") or not args.windows_peer.is_file()
                or not args.windows_peer.with_name("chirp_mls_native.dll").is_file()):
            parser.error("Use two different emulators and a Windows protocol test executable with its DLL, without --livekit")
    if args.silent_frames and not args.livekit:
        parser.error("--silent-frames requires --livekit")
    if args.telecom and not args.livekit:
        parser.error("--telecom requires --livekit")
    recording = any((args.recording, args.recording_rejoin, args.recording_background, args.recording_rotation,
                     args.recording_pair, args.mixed_recording_rotation))
    if args.telecom_only and (not args.livekit or recording or args.telecom or args.silent_frames):
        parser.error("Use --telecom-only with --livekit and without other scenarios")
    if recording and (not args.livekit or args.telecom or args.silent_frames or args.rotation or args.peer_exit):
        parser.error("AudioRecord tests run separately and require --livekit")
    if args.peer_exit and not args.silent_frames:
        parser.error("--peer-exit requires --silent-frames")
    if args.rotation and not args.silent_frames:
        parser.error("--rotation requires --silent-frames")
    if args.livekit:
        if not args.livekit.is_file():
            parser.error("Specify an existing local LiveKit server executable")
        args.livekit = args.livekit.resolve(strict=True)
    tool = shutil.which("adb")
    if not tool:
        parser.error("Add the Android SDK platform-tools directory to PATH")
    env = fixture_env()
    for key in ("ADB_SERVER_SOCKET", "ANDROID_ADB_SERVER_ADDRESS", "ANDROID_ADB_SERVER_PORT", "ANDROID_SERIAL"):
        env.pop(key, None)
    if not 1024 <= args.adb_port <= 65535:
        parser.error("Expected a local ADB port from 1024 to 65535")
    adb = [tool, "-H", "127.0.0.1", "-P", str(args.adb_port), "-s", args.serial]

    devices = [adb]
    if args.peer_serial:
        devices.append([*adb[:-1], args.peer_serial])
    for target in devices:
        def shell(*cmd):
            return subprocess.check_output([*target, "shell", *cmd], env=env, text=True, timeout=15).strip()
        if shell("getprop", "ro.hardware") not in ("ranchu", "goldfish"):
            parser.error("Expected a dedicated Android emulator")
        if RUNNER not in shell("pm", "list", "instrumentation", APP):
            parser.error("Install both current debug APKs on this emulator first")
        permissions = shell("dumpsys", "package", APP)
        if recording and target == adb:
            if "android.permission.RECORD_AUDIO: granted=true" not in permissions:
                parser.error("AudioRecord requires RECORD_AUDIO already granted on the disposable emulator")
        elif (args.livekit or args.peer_serial) and "android.permission.RECORD_AUDIO: granted=false" not in permissions:
            parser.error("Deny RECORD_AUDIO for listeners and synthetic tests")
        if (args.livekit or args.peer_serial) and int(shell("getprop", "ro.build.version.sdk")) >= 37 and (
                "android.permission.ACCESS_LOCAL_NETWORK: granted=true" not in permissions):
            parser.error("Grant ACCESS_LOCAL_NETWORK on the disposable API 37+ emulator")
    if recording:
        print("AudioRecord on a disposable emulator without host audio. No permissions will be changed.", flush=True)
    elif args.livekit:
        print("LiveKit requires RECORD_AUDIO denied and, on API 37+, ACCESS_LOCAL_NETWORK granted. "
              "This test does not change permissions.", flush=True)
    root = ROOT / ".build"
    root.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root, prefix="android-gateway-") as work:
        with gateway(Path(work), args.livekit) as (port, invite, cert, bootstrap):
            with ExitStack() as forwards:
                for target in devices:
                    subprocess.run([*target, "reverse", "--no-rebind", port, port], env=env, timeout=15, check=True)
                    forwards.callback(subprocess.run, [*target, "reverse", "--remove", port], env=env, timeout=15, check=True)
                if args.recording_pair:
                    return mixed_room(Path(work), devices, env, None, invite, cert, bootstrap, pair_signal=args.signal)
                if args.peer_serial or args.mixed_recording_rotation:
                    return mixed_room(Path(work), devices, env, args.windows_peer.resolve(), invite, cert, bootstrap,
                                      mixed=args.mixed_recording_rotation)
                instrument(adb, env, invite, cert, bootstrap, media=args.livekit is not None,
                           frames=args.silent_frames, peer_exit=args.peer_exit, rotation=args.rotation,
                           telecom=args.telecom, recording=args.recording, recording_rotation=args.recording_rotation,
                           signal=args.signal, late_listener=args.late_listener, background=args.recording_background,
                           members=args.member_changes, telecom_only=args.telecom_only, recording_rejoin=args.recording_rejoin)


if __name__ == "__main__":
    main()
