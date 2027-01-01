"""Check completion, graph sizes and witnesses for P1, V2, A1 and A2."""

import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
VERSION = "1.8.0"
JAR = f"tla2tools-{VERSION}.jar"
URL = f"https://github.com/tlaplus/tlaplus/releases/download/v{VERSION}/tla2tools.jar"
SHA256 = "31fe0a81bb10c68f42b1a3fbfb9b3134122e866bfe6191869291b4d41a55191c"
WITNESSES = {
    "activation", "cancellation", "revocation", "late", "grace", "renewal", "expiry",
    "sweepAuth", "sweepRound", "sweepGrace", "cutReceipt", "invalidReplacement",
}
SWITCH = {
    "anchor", "baseExpiry", "earlyFailure", "expiry", "foreign", "formal", "grace",
    "inFlight", "isolation", "lateFailure", "lateReply", "ordinary", "revocation", "unverified",
    "earlierBase", "pastBase",
}
HANDOFF = {
    "active", "ffiDrop", "fraction", "gap", "hostDrop", "issueExpiry", "postDrop", "preDrop",
    "rebind", "revocation", "staleCapture", "transmit", "twoSwitches", "writerAfter", "writerBefore",
    "cutThenRenew", "graceJump",
}
MODULES = {"PermitAuth": "PermitMC", "SwitchRotate": "SwitchMC", "HandoffPair": "HandoffMC"}
# Configuration -> initial states, generated, distinct, BFS depth, required paths.
# Replay has one initial state and one terminal self-loop per case.
MODELS = {
    "PermitReplay": (12, 121, 109, 13, set()),
    "PermitMC": (1, 2636206, 99693, 13, WITNESSES),
    "PermitAuth": (1, 8307721, 340549, 18, WITNESSES | {"shortening", "replaceAnchor"}),
    "Delivery": (86, 563, 477, 8, {
        "active", "previous", "ambiguous", "failedCleanup", "lastSample",
        "shortActiveLive", "shortActiveEnd", "lateExpiry", "postDrop", "ffiDrop", "txDrop",
    }),
    "Targets": (1560, 3120, 1560, 1, set()),
    "SwitchReplay": (29, 299, 270, 15, set()),
    "SwitchMC": (12, 217333, 12766, 12, SWITCH | {"first", "join", "add", "recover", "shrink", "pending"}),
    "SwitchRotate": (12, 12349951, 627274, 15, SWITCH | {
        "rotate", "gapAtFreeze", "suspended", "proof", "grantOnly", "left999", "left1000", "left1001",
        "fourSamples", "installedExpiry",
    }),
    "HandoffReplay": (126, 790, 664, 6, set()),
    "HandoffMC": (9, 1436132, 447683, 11, HANDOFF | {"newPeer", "newSource"}),
    "HandoffPair": (2, 1054183, 431856, 17, HANDOFF | {"overlap", "drainBoth", "pairRenewal"}),
}


def witness_group(name):
    if name.startswith("Switch") or name == "Targets":
        return "A1"
    if name.startswith("Handoff"):
        return "A2"
    return "V2" if name == "Delivery" else "P1"


def java():
    if "JAVA_HOME" in os.environ:
        return Path(os.environ["JAVA_HOME"]) / "bin/java"
    if sys.platform == "darwin" and shutil.which("java") == "/usr/bin/java":
        # macOS also has a /usr/bin/java launcher when no JDK is installed.
        if subprocess.run(["/usr/libexec/java_home"], capture_output=True).returncode:
            for ide in ("Android Studio", "IntelliJ IDEA", "GoLand", "PyCharm"):
                runtime = Path(f"/Applications/{ide}.app/Contents/jbr/Contents/Home/bin/java")
                if runtime.is_file():
                    return runtime
    return "java"


def check(name, log):
    def require(ok, message):
        if not ok:
            raise ValueError(f"{name}: {message}")

    # TLC -tool emits numbered, delimited messages. Ignore periodic progress.
    def message(code):
        blocks = re.findall(rf"^@!@!@STARTMSG {code}:0 @!@!@\n(.*?)\n@!@!@ENDMSG {code} @!@!@$",
                            log, re.MULTILINE | re.DOTALL)
        require(len(blocks) == 1, f"missing or repeated TLC message {code}")
        return blocks[0]

    require(not re.search(r"STARTMSG \d+:[1-9]|^Warning:|^Error:", log, re.MULTILINE),
            "TLC reported an error or warning")
    require("breadth-first search Model-Checking with fp 0 and seed 1 with 1 worker " in message(2187),
            "unexpected search configuration")
    require(message(2193).startswith("Model checking completed. No error has been found."),
            "incomplete model check")
    init, generated, distinct, depth, needed = MODELS[name]
    require(re.match(rf"Finished computing initial states: {init} distinct states? generated ", message(2190)),
            "unexpected initial states")
    require(message(2199) == f"{generated} states generated, {distinct} distinct states found, "
            "0 states left on queue.", "unexpected state counts or nonempty queue")
    require(message(2194) == f"The depth of the complete state graph search is {depth}.",
            "unexpected search depth")
    require(message(2186).startswith("Finished in "), "missing completion")
    observed = re.findall(r'^<<"(\w+)", "(\w+)">>$', log, re.MULTILINE)
    expected = [(witness_group(name), label) for label in needed]
    require(sorted(observed) == sorted(expected), f"unexpected witnesses: {observed}")


def run(work):
    runtime = java()
    version = subprocess.check_output([runtime, "-version"], text=True, stderr=subprocess.STDOUT)
    print(f"TLC {VERSION} with {runtime}: {version.splitlines()[0]}", flush=True)
    for name, (_, generated, distinct, depth, _) in MODELS.items():
        module = MODULES.get(name, name)
        output = work / f"{name}.log"
        config = (HERE / f"{name}.cfg").read_text(encoding="utf-8").splitlines()
        if config[-3:] != ["INIT Init", "NEXT Next", "INVARIANT Safe"]:
            raise ValueError(f"{name}: unexpected initial state, next action or invariant")
        print(f"Running {name}.cfg ...", flush=True)
        with output.open("w", encoding="utf-8") as log:
            subprocess.run([runtime, "-XX:+UseParallelGC", "-Xmx1536m", "-jar", work / JAR,
                            "-workers", "1", "-seed", "1", "-fp", "0", "-noGenerateSpecTE",
                            "-tool", "-metadir", work / f"meta-{name}", "-config", f"{name}.cfg",
                            f"{module}.tla"], cwd=HERE, timeout=600, stdout=log,
                           stderr=subprocess.STDOUT, check=True)
        check(name, output.read_text(encoding="utf-8"))
        print(f"PASS {name}: {generated} generated, {distinct} distinct, depth {depth}, queue 0.", flush=True)
