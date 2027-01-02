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

@MainActor @Test func settingsChangesExposeZeroAndNeverMistakeAnAcknowledgementForALimit() throws {
    let client = try TunnelHTTP2()
    defer { client.close() }
    let peer = EmbeddedChannel(handler: NIOHTTP2Handler(mode: .server, initialSettings: [
        HTTP2Setting(parameter: .maxConcurrentStreams, value: 9)
    ]))
    defer { _ = try? peer.finish() }
    try peer.connect(to: SocketAddress(ipAddress: "::1", port: 0)).wait()
    try peer.writeInbound(ByteBuffer(bytes: client.drain()))
    func receiveSettings() throws {
        while let frame = try peer.readOutbound(as: ByteBuffer.self) {
            #expect(try client.receive(Data(frame.readableBytesView)).isEmpty)
        }
        let ack = try client.drain()
        if !ack.isEmpty { try peer.writeInbound(ByteBuffer(bytes: ack)) }
    }
    try receiveSettings()
    #expect(client.maxConcurrentStreams == 9)
    for value in [0, 1, 16, 64] {
        try peer.writeOutbound(HTTP2Frame(streamID: .rootStream, payload: .settings(.settings([
            HTTP2Setting(parameter: .maxConcurrentStreams, value: value)
        ]))))
        try receiveSettings()
        #expect(client.maxConcurrentStreams == value)
        try peer.writeOutbound(HTTP2Frame(streamID: .rootStream, payload: .settings(.settings([
            HTTP2Setting(parameter: .maxHeaderListSize, value: 8192)
        ]))))
        try receiveSettings()
        #expect(client.maxConcurrentStreams == value)
    }
}
