import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Low-latency hardware VideoToolbox encoder outputting Annex-B (00 00 00 01) HEVC/H.264 NALUs
/// with VPS/SPS/PPS prepended on every keyframe for instant Android MediaCodec decode & recovery.
final class VideoEncoder {
    private var session: VTCompressionSession?
    private let config: FeederConfig
    private let isHEVC: Bool
    private let onEncoded: (Data, Bool, UInt64) -> Void

    init(config: FeederConfig, onEncoded: @escaping (Data, Bool, UInt64) -> Void) throws {
        self.config = config
        self.isHEVC = (config.codec.lowercased() != "h264")
        self.onEncoded = onEncoded
        try setupSession()
    }

    private func setupSession() throws {
        let codecType: CMVideoCodecType = isHEVC ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264

        var sess: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(config.width),
            height: Int32(config.height),
            codecType: codecType,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &sess
        )
        guard status == noErr, let s = sess else {
            throw NSError(domain: "VideoEncoder", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "VTCompressionSessionCreate failed: \(status)"
            ])
        }

        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: (config.bitrateKbps * 1000) as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: config.fps as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: config.keyframeIntervalSec as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(s)
        self.session = s
    }

    func encode(pixelBuffer: CVPixelBuffer, captureTsUs: UInt64, forceKeyframe: Bool = false) {
        guard let s = session else { return }
        let pts = CMTime(value: Int64(captureTsUs), timescale: 1_000_000)
        var props: [CFString: Any]? = nil
        if forceKeyframe {
            props = [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!]
        }
        VTCompressionSessionEncodeFrame(
            s,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: .invalid,
            frameProperties: props as CFDictionary?,
            infoFlagsOut: nil
        ) { [weak self] status, _, sampleBuffer in
            if status != noErr {
                print("[VideoEncoder] encode callback error: \(status)")
                return
            }
            guard let sb = sampleBuffer, let self = self else { return }

            var isKeyframe = false
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
               let first = attachments.first {
                let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
                isKeyframe = !notSync
            }

            let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]
            var annexB = Data()
            annexB.reserveCapacity(65536)

            if isKeyframe, let fmt = CMSampleBufferGetFormatDescription(sb) {
                if self.isHEVC {
                    var count = 0
                    CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
                    for idx in 0..<count {
                        var ptr: UnsafePointer<UInt8>?
                        var size = 0
                        if CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(fmt, parameterSetIndex: idx, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
                           let p = ptr, size > 0 {
                            annexB.append(contentsOf: startCode)
                            annexB.append(p, count: size)
                        }
                    }
                } else {
                    var count = 0
                    CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
                    for idx in 0..<count {
                        var ptr: UnsafePointer<UInt8>?
                        var size = 0
                        if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: idx, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
                           let p = ptr, size > 0 {
                            annexB.append(contentsOf: startCode)
                            annexB.append(p, count: size)
                        }
                    }
                }
            }

            if let dataBuf = CMSampleBufferGetDataBuffer(sb) {
                var totalLen = 0
                var dataPtr: UnsafeMutablePointer<Int8>?
                if CMBlockBufferGetDataPointer(dataBuf, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLen, dataPointerOut: &dataPtr) == kCMBlockBufferNoErr,
                   let base = dataPtr {
                    let raw = UnsafeRawPointer(base)
                    var offset = 0
                    while offset + 4 <= totalLen {
                        let nalLenBE = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                        let nalLen = Int(UInt32(bigEndian: nalLenBE))
                        offset += 4
                        guard nalLen > 0, offset + nalLen <= totalLen else { break }
                        annexB.append(contentsOf: startCode)
                        annexB.append(raw.advanced(by: offset).assumingMemoryBound(to: UInt8.self), count: nalLen)
                        offset += nalLen
                    }
                }
            }

            if !annexB.isEmpty {
                self.onEncoded(annexB, isKeyframe, captureTsUs)
            }
        }
    }

    func invalidate() {
        if let s = session {
            VTCompressionSessionInvalidate(s)
            session = nil
        }
    }
}
