import AVFoundation
import Foundation
import VideoToolbox
import os

enum DecodeFailure: Error {
    case noVideo, readFailed(String), session(OSStatus), frame(OSStatus), noDecodedFrame
}

@main
struct HardwareDecode {
    static func main() async {
        do {
            try await decode(CommandLine.arguments[1])
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }

    static func decode(_ path: String) async throws {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw DecodeFailure.noVideo
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else {
            throw DecodeFailure.readFailed("startReading: \(String(describing: reader.error))")
        }
        var first: CMSampleBuffer?
        var format: CMFormatDescription?
        for _ in 0..<32 {
            guard let buffer = output.copyNextSampleBuffer() else { break }
            if let description = CMSampleBufferGetFormatDescription(buffer), CMSampleBufferGetNumSamples(buffer) > 0 {
                first = buffer
                format = description
                break
            }
        }
        guard let first, let format else {
            throw DecodeFailure.readFailed("copyNextSampleBuffer: \(reader.status.rawValue) \(String(describing: reader.error))")
        }
        let spec = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
        var decoder: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: spec,
            imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &decoder
        )
        guard status == noErr, let decoder else { throw DecodeFailure.session(status) }
        defer { VTDecompressionSessionInvalidate(decoder) }
        var sample: CMSampleBuffer? = first
        let decoded = OSAllocatedUnfairLock(initialState: false)
        var count = 0
        while let buffer = sample {
            sample = output.copyNextSampleBuffer()
            guard CMSampleBufferGetNumSamples(buffer) > 0 else { continue }
            let status = VTDecompressionSessionDecodeFrame(
                decoder, sampleBuffer: buffer, flags: [], infoFlagsOut: nil
            ) { status, _, image, _, _ in
                let producedImage = status == noErr && image != nil
                decoded.withLock { $0 = $0 || producedImage }
            }
            guard status == noErr else { throw DecodeFailure.frame(status) }
            count += 1
        }
        if reader.status == .failed {
            throw DecodeFailure.readFailed("copyNextSampleBuffer: \(String(describing: reader.error))")
        }
        guard count > 0, decoded.withLock({ $0 }) else { throw DecodeFailure.noDecodedFrame }
    }
}
