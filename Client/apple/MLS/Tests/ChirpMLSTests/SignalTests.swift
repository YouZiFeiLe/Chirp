import ChirpMLS
import Foundation
import NIOCore
import NIOEmbedded
import NIOHTTP2
import Testing

@MainActor @Test func swiftSDKIsDeclaredOnlyOnMediaSignalStreams() throws {
    let client = try TunnelHTTP2()
    defer { client.close() }
    let peer = EmbeddedChannel(handler: NIOHTTP2Handler(mode: .server))
    defer { _ = try? peer.finish() }
    try peer.connect(to: SocketAddress(ipAddress: "::1", port: 0)).wait()

    let host = "fixture.test"
    let early = try client.openSignal(authority: host, room: "friends", entry: "a", offer: Data([1]))
    let late = try client.openSignal(authority: host, room: "friends", entry: "b", offer: nil)
    let other = try client.request(authority: host, path: "/state", body: Data())
    try peer.writeInbound(ByteBuffer(bytes: client.drain()))

    var observed = [Int: [String]]()
    while let frame = try peer.readInbound(as: HTTP2Frame.self) {
        if case .headers(let headers) = frame.payload {
            observed[Int(frame.streamID)] = headers.headers["chirp-media-sdk"]
        }
    }
    #expect(observed == [early: ["swift"], late: ["swift"], other: []])
}
