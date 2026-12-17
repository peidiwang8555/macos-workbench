import AVFoundation
import CoreMedia

@main enum AudioWriterTests {
    static func sample(rate: Double, channels: UInt32, interleaved: Bool) throws -> CMSampleBuffer {
        let count = Int(rate / 4)
        let audioFormat: AVAudioFormat
        if channels == 3 {
            let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_3_0_A)!
            audioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: interleaved, channelLayout: layout)
        } else {
            audioFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: interleaved)!
        }
        let audio = AVAudioPCMBuffer(pcmFormat: audioFormat, frameCapacity: AVAudioFrameCount(count))!
        audio.frameLength = AVAudioFrameCount(count)
        for frame in 0..<count {
            for channel in 0..<Int(channels) {
                let value = Float(sin(2 * Double.pi * 440 * Double(frame) / rate) * 0.2)
                if interleaved { audio.floatChannelData![0][frame * Int(channels) + channel] = value }
                else { audio.floatChannelData![channel][frame] = value }
            }
        }
        var description = audioFormat.streamDescription.pointee
        var format: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &description,
            layoutSize: channels == 3 ? MemoryLayout<AudioChannelLayout>.size : 0, layout: channels == 3 ? audioFormat.channelLayout?.layout : nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format) == noErr else { throw WorkbenchError.message("fixture format") }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Int32(rate)), presentationTimeStamp: CMTime(seconds: 100.25, preferredTimescale: Int32(rate)), decodeTimeStamp: .invalid)
        var buffer: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format, sampleCount: count, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &buffer) == noErr,
            let buffer, CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: audio.audioBufferList) == noErr else {
            throw WorkbenchError.message("fixture sample buffer")
        }
        return buffer
    }

    static func main() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("workbench-audio-writer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let formats: [(Double, UInt32, Bool)] = [(48_000, 1, true), (24_000, 1, false), (16_000, 1, false),
            (44_100, 1, false), (48_000, 2, false), (44_100, 3, false)]
        for (rate, channels, interleaved) in formats {
            do {
                let sample = try sample(rate: rate, channels: channels, interleaved: interleaved)
                let name = "合成测试-\(Int(rate))-\(channels).m4a"
                let writer = try AudioTrackWriter(sample: sample, directory: directory, file: name, sessionStart: 100)
                try writer.append(sample)
                try await writer.finish()
                let asset = AVURLAsset(url: directory.appendingPathComponent(name))
                let duration = try await asset.load(.duration).seconds
                guard abs(writer.offset - 0.25) < 0.001, abs(writer.duration - 0.25) < 0.001,
                      duration > 0.2, duration < 0.4 else { throw WorkbenchError.message("Audio writer lost its timing or duration.") }
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                guard tracks.count == 1 else { throw WorkbenchError.message("Audio file has no playable audio track.") }
                let descriptions = try await tracks[0].load(.formatDescriptions)
                guard let format = descriptions.first, let output = CMAudioFormatDescriptionGetStreamBasicDescription(format),
                      output.pointee.mSampleRate == 48_000, output.pointee.mChannelsPerFrame == min(2, channels) else {
                    throw WorkbenchError.message("Audio was not converted to the supported output format.")
                }
            } catch { throw WorkbenchError.message("\(Int(rate)) Hz / \(channels) channels audio failed: \(error as NSError)") }
        }
        print("PASS: 6 PCM formats to AAC, including 16/24/44.1/48 kHz, planar and 1/2/3 channels; source timing preserved; no device capture.")
    }
}
