"""Build private LiveKit and WebRTC overlays without editing the module cache or root module."""
from pathlib import Path
import json
import shutil
import stat
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
LIVEKIT = "github.com/livekit/server-sdk-go/v2"
WEBRTC = "github.com/pion/webrtc/v4"
DTLS = "github.com/pion/dtls/v4"


def run(*args):
    return subprocess.check_output(["go", *args], cwd=ROOT, encoding="utf-8")


def overlay(dest, module, version, files):
    info = json.loads(run("list", "-m", "-json", module))
    if info["Version"] != version or "Replace" in info:
        raise ValueError(f"review the transport adapter before changing {module}")
    if "Dir" not in info:
        run("mod", "download", module)
        info = json.loads(run("list", "-m", "-json", module))
    source = Path(info["Dir"])
    target = dest / (("livekit-" if module == LIVEKIT else "webrtc-") + version)
    missing = set(files)
    for item in source.rglob("*"):
        if not item.is_file():
            continue
        path = item.relative_to(source).as_posix()
        out = target / path
        out.parent.mkdir(parents=True, exist_ok=True)
        data = item.read_bytes()
        if path in files:
            missing.remove(path)
            data = patch(path, data.decode(), files[path]).encode()
        if out.exists():
            if out.read_bytes() == data:
                continue
            out.chmod(stat.S_IREAD | stat.S_IWRITE)
        out.write_bytes(data)
    if missing:
        raise ValueError(f"missing {module} patch targets: {sorted(missing)}")
    return target.as_posix()


def prepare(modfile):
    modfile = modfile.resolve()
    dest = modfile.parent
    if dest == ROOT or modfile.name != 'windows.mod':
        raise ValueError("expected an isolated windows.mod")
    dest.mkdir(parents=True, exist_ok=True)
    # Count the expected DTLS imports per patched file, including subpackages.
    sdk = overlay(dest, LIVEKIT, "v2.20.1", {
        "engine.go": 0, "localparticipant.go": 0, "room.go": 1, "signalling/interfaces.go": 1, "transport.go": 2,
    })
    rtc = overlay(dest, WEBRTC, "v4.2.30", {
        "certificate.go": 1, "constants.go": 1, "dtlstransport.go": 2, "settingengine.go": 3,
    })
    for ext in (".mod", ".sum"):
        shutil.copyfile(ROOT / ("go" + ext), modfile.with_suffix(ext))
    # ICE and STUN still depend on DTLS v3 independently of WebRTC.
    with modfile.with_suffix(".sum").open("ab") as sums:
        sums.write(Path(__file__).with_name("dtls.sum").read_bytes())
    run("mod", "edit", "-modfile=" + str(modfile), f"-replace={LIVEKIT}={sdk}",
        f"-replace={WEBRTC}={rtc}", f"-require={DTLS}@v4.0.4")


def patch(name, source, dtls_imports):
    def change(anchor, new, count=1):
        nonlocal source
        if source.count(anchor) != count:
            raise ValueError(f"review {name} around {anchor!r}")
        source = source.replace(anchor, new)

    change('"github.com/pion/dtls/v3', '"' + DTLS, dtls_imports)

    if name == "engine.go":
        # The audio-only SFU rejects video m-lines without a MID. Pion then
        # cannot create the follow-up offer that binds the microphone.
        change("initialMediaSectionsVideo = 3", "initialMediaSectionsVideo = 0")
        change("type RTCEngine struct {", """type RTCEngine struct {
    chirpLifetime context.Context
    chirpDone <-chan struct{}
    chirpSignal signalling.SignalTransport
    chirpEnded func()
""")
        source += """
// Installed once on a fresh room, before Join recreates the transport.
func (r *Room) ChirpTransport(ctx context.Context, s signalling.SignalTransport, ended func()) signalling.SignalHandler {
    r.engine.chirpLifetime, r.engine.chirpDone = ctx, ctx.Done()
    r.engine.chirpSignal, r.engine.chirpEnded = s, ended
    return r.engine.signalHandler
}
"""
        change("e.signalTransport = signalling.NewSignalTransportWebSocket(", """if e.chirpSignal != nil {
        e.signalTransport = e.chirpSignal
        return
    }
    e.signalTransport = signalling.NewSignalTransportWebSocket(""")
        change("req, err := e.signalling.HTTPRequestForValidate(", """if e.chirpSignal != nil { return ErrCannotConnectSignal }
    req, err := e.signalling.HTTPRequestForValidate(""")
        change("// requestRecovery applies", """if e.chirpSignal != nil {
        e.chirpEnded()
        return
    }
    // requestRecovery applies""")
        change("configuration := e.makeRTCConfiguration(iceServers, clientConfig)",
               """if e.chirpSignal != nil { iceServers, clientConfig = nil, nil }
    configuration := e.makeRTCConfiguration(iceServers, clientConfig)""")
        change("return waitUntilConnected(context.Background(), timeout, func() bool {", """ctx := e.chirpLifetime
    if ctx == nil { ctx = context.Background() }
    return waitUntilConnected(ctx, timeout, func() bool {""")
    elif name == "localparticipant.go":
        # PublishTrack waits without a Context. The admission can end before
        # the server confirms publication. Do not block cleanup for 10s.
        change("case pubRes = <-pubChan:", """case <-p.engine.chirpDone:
        return nil, ErrNoPeerConnection
    case pubRes = <-pubChan:
        if pubRes == nil || pubRes.Track == nil { return nil, ErrNoPeerConnection }""", 2)
    elif name == "transport.go":
        change("se := webrtc.SettingEngine{}", """if err := webrtc.ConfigureStatsInterceptor(i); err != nil {
        return nil, err
    }
    se := webrtc.SettingEngine{}
    se.SetNetworkTypes([]webrtc.NetworkType{webrtc.NetworkTypeUDP4, webrtc.NetworkTypeUDP6})""")
        # In server role the first common group wins. In client role the first
        # group supplies the initial key share. Keep the SDK's explicit override.
        change("se.SetDTLSEllipticCurves(params.DTLSEllipticCurves...)", """se.SetDTLSEllipticCurves(params.DTLSEllipticCurves...)
    } else {
        se.SetDTLSEllipticCurves(dtlsElliptic.X25519MLKEM768, dtlsElliptic.X25519, dtlsElliptic.P256, dtlsElliptic.P384)""")
    elif name == "settingengine.go":
        change('dtlsElliptic "github.com/pion/dtls/v4/pkg/crypto/elliptic"',
               'dtlsCipherSuite "github.com/pion/dtls/v4/pkg/crypto/ciphersuite"\n'
               '\tdtlsElliptic "github.com/pion/dtls/v4/pkg/crypto/elliptic"')
        change("dtls.CipherSuiteID", "dtlsCipherSuite.ID", 2)
        change("dtls.CipherSuite", "dtlsCipherSuite.Suite", 2)
        change("handshake.MessageCertificateRequest", "handshake.Message", 2)
    elif name == "dtlstransport.go":
        change("dtls.ClientWithOptions(", "dtls.Client(")
        change("dtls.ServerWithOptions(", "dtls.Server(")
        change('// Pion WebRTC@v4 only negotiates DTLS 1.2.\n\t\tstats.TLSVersion = "FEFD"\n\t\t', '')
        change("stats.DTLSCipher = dtls.CipherSuiteName(state.CipherSuiteID)",
               'stats.TLSVersion = fmt.Sprintf("%04X", uint16(state.NegotiatedVersion()))\n'
               '\t\t\tstats.DTLSCipher = state.CipherSuiteID.String()')
    return "// Modified by Chirp for V6 admission-bound media transport.\n" + source


if __name__ == "__main__":
    prepare(Path(sys.argv[1]))
