import Cocoa
import CoreMedia
import CoreVideo
import FlutterMacOS
import VideoToolbox

/// Hardware-decodes the H.264 stream produced by scrcpy-server and exposes the
/// decoded frames to Flutter as a `Texture`, so mirroring renders inside the
/// app window instead of in a separate scrcpy window.
///
/// Channel `ThruWire/native_mirror`:
///   create()                         -> textureId (Int)
///   push({id, data, config})         -> nil   (Annex-B H.264 access unit)
///   dispose({id})                    -> nil
/// Native -> Dart:
///   size({id, width, height})        decoded frame size changed
final class NativeMirrorPlugin: NSObject {
  private let channel: FlutterMethodChannel
  private let textures: FlutterTextureRegistry
  private var sessions: [Int64: MirrorSession] = [:]

  init(registrar: FlutterPluginRegistrar) {
    channel = FlutterMethodChannel(
      name: "ThruWire/native_mirror",
      binaryMessenger: registrar.messenger
    )
    textures = registrar.textures
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "create":
      let texture = MirrorTexture()
      let id = textures.register(texture)
      let session = MirrorSession(id: id, texture: texture, registry: textures)
      session.onSize = { [weak self] width, height in
        DispatchQueue.main.async {
          self?.channel.invokeMethod(
            "size", arguments: ["id": id, "width": width, "height": height])
        }
      }
      sessions[id] = session
      result(id)

    case "push":
      guard let args = call.arguments as? [String: Any],
        let id = (args["id"] as? NSNumber)?.int64Value,
        let data = args["data"] as? FlutterStandardTypedData,
        let session = sessions[id]
      else {
        result(nil)
        return
      }
      session.push(data.data, isConfig: (args["config"] as? Bool) ?? false)
      result(nil)

    case "dispose":
      if let args = call.arguments as? [String: Any],
        let id = (args["id"] as? NSNumber)?.int64Value,
        let session = sessions.removeValue(forKey: id)
      {
        session.shutdown()
        textures.unregisterTexture(id)
      }
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

/// Holds the most recent decoded frame for Flutter's texture pipeline.
final class MirrorTexture: NSObject, FlutterTexture {
  private let lock = NSLock()
  private var latest: CVPixelBuffer?

  func update(_ buffer: CVPixelBuffer) {
    lock.lock()
    latest = buffer
    lock.unlock()
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock()
    defer { lock.unlock() }
    guard let buffer = latest else { return nil }
    return Unmanaged.passRetained(buffer)
  }
}

/// One decoder + texture pair. All decoding happens on a private serial queue.
final class MirrorSession {
  private let id: Int64
  private let texture: MirrorTexture
  private weak var registry: FlutterTextureRegistry?
  private let queue = DispatchQueue(label: "ThruWire.native_mirror.decode", qos: .userInteractive)

  private var sps: Data?
  private var pps: Data?
  private var format: CMVideoFormatDescription?
  private var decoder: VTDecompressionSession?
  private var dimensions = CMVideoDimensions(width: 0, height: 0)
  private var isShutdown = false

  var onSize: ((Int, Int) -> Void)?

  init(id: Int64, texture: MirrorTexture, registry: FlutterTextureRegistry) {
    self.id = id
    self.texture = texture
    self.registry = registry
  }

  func push(_ data: Data, isConfig: Bool) {
    queue.async { [weak self] in
      guard let self = self, !self.isShutdown else { return }
      self.process(data)
    }
  }

  func shutdown() {
    queue.async { [weak self] in
      guard let self = self else { return }
      self.isShutdown = true
      self.teardownDecoder()
    }
  }

  // MARK: - Annex-B handling

  /// Splits an Annex-B buffer into NAL units (without start codes).
  private func splitNALs(_ data: Data) -> [Data] {
    let bytes = [UInt8](data)
    var nals: [Data] = []
    var starts: [(payload: Int, prefix: Int)] = []
    var i = 0
    while i + 2 < bytes.count {
      if bytes[i] == 0 && bytes[i + 1] == 0 {
        if bytes[i + 2] == 1 {
          starts.append((i + 3, i))
          i += 3
          continue
        }
        if i + 3 < bytes.count && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
          starts.append((i + 4, i))
          i += 4
          continue
        }
      }
      i += 1
    }
    for (index, start) in starts.enumerated() {
      let end = index + 1 < starts.count ? starts[index + 1].prefix : bytes.count
      if end > start.payload {
        nals.append(Data(bytes[start.payload..<end]))
      }
    }
    return nals
  }

  private func process(_ data: Data) {
    var slices: [Data] = []
    var newSps: Data?
    var newPps: Data?

    for nal in splitNALs(data) {
      guard let first = nal.first else { continue }
      switch first & 0x1F {
      case 7: newSps = nal
      case 8: newPps = nal
      case 1, 5: slices.append(nal)
      default: break
      }
    }

    if let newSps = newSps, let newPps = newPps {
      if newSps != sps || newPps != pps || format == nil {
        sps = newSps
        pps = newPps
        rebuildDecoder()
      }
    }

    guard !slices.isEmpty, let session = decoder, let format = format else { return }

    // Annex-B -> AVCC (4-byte big-endian length prefix).
    var avcc = Data()
    for nal in slices {
      var length = UInt32(nal.count).bigEndian
      avcc.append(Data(bytes: &length, count: 4))
      avcc.append(nal)
    }
    decode(avcc, session: session, format: format)
  }

  // MARK: - VideoToolbox

  private func rebuildDecoder() {
    teardownDecoder()
    guard let sps = sps, let pps = pps else { return }

    var newFormat: CMVideoFormatDescription?
    let status = sps.withUnsafeBytes { (spsRaw: UnsafeRawBufferPointer) -> OSStatus in
      pps.withUnsafeBytes { (ppsRaw: UnsafeRawBufferPointer) -> OSStatus in
        guard let spsBase = spsRaw.bindMemory(to: UInt8.self).baseAddress,
          let ppsBase = ppsRaw.bindMemory(to: UInt8.self).baseAddress
        else { return -1 }
        let pointers = [spsBase, ppsBase]
        let sizes = [sps.count, pps.count]
        return CMVideoFormatDescriptionCreateFromH264ParameterSets(
          allocator: kCFAllocatorDefault,
          parameterSetCount: 2,
          parameterSetPointers: pointers,
          parameterSetSizes: sizes,
          nalUnitHeaderLength: 4,
          formatDescriptionOut: &newFormat
        )
      }
    }
    guard status == noErr, let newFormat = newFormat else { return }

    let attributes: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
      kCVPixelBufferMetalCompatibilityKey: true,
      kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
    ]

    var newSession: VTDecompressionSession?
    let createStatus = VTDecompressionSessionCreate(
      allocator: kCFAllocatorDefault,
      formatDescription: newFormat,
      decoderSpecification: nil,
      imageBufferAttributes: attributes as CFDictionary,
      outputCallback: nil,
      decompressionSessionOut: &newSession
    )
    guard createStatus == noErr, let newSession = newSession else { return }
    VTSessionSetProperty(
      newSession, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)

    format = newFormat
    decoder = newSession

    let dims = CMVideoFormatDescriptionGetDimensions(newFormat)
    if dims.width != dimensions.width || dims.height != dimensions.height {
      dimensions = dims
      onSize?(Int(dims.width), Int(dims.height))
    }
  }

  private func teardownDecoder() {
    if let session = decoder {
      VTDecompressionSessionWaitForAsynchronousFrames(session)
      VTDecompressionSessionInvalidate(session)
    }
    decoder = nil
    format = nil
  }

  private func decode(_ avcc: Data, session: VTDecompressionSession, format: CMVideoFormatDescription) {
    var blockBuffer: CMBlockBuffer?
    let length = avcc.count
    var status = CMBlockBufferCreateWithMemoryBlock(
      allocator: kCFAllocatorDefault,
      memoryBlock: nil,
      blockLength: length,
      blockAllocator: kCFAllocatorDefault,
      customBlockSource: nil,
      offsetToData: 0,
      dataLength: length,
      flags: 0,
      blockBufferOut: &blockBuffer
    )
    guard status == kCMBlockBufferNoErr, let block = blockBuffer else { return }

    status = avcc.withUnsafeBytes { raw -> OSStatus in
      guard let base = raw.baseAddress else { return -1 }
      return CMBlockBufferReplaceDataBytes(
        with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
    }
    guard status == kCMBlockBufferNoErr else { return }

    var sampleBuffer: CMSampleBuffer?
    var sampleSize = length
    var timing = CMSampleTimingInfo(
      duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
    status = CMSampleBufferCreateReady(
      allocator: kCFAllocatorDefault,
      dataBuffer: block,
      formatDescription: format,
      sampleCount: 1,
      sampleTimingEntryCount: 1,
      sampleTimingArray: &timing,
      sampleSizeEntryCount: 1,
      sampleSizeArray: &sampleSize,
      sampleBufferOut: &sampleBuffer
    )
    guard status == noErr, let sample = sampleBuffer else { return }

    var infoFlags = VTDecodeInfoFlags()
    VTDecompressionSessionDecodeFrame(
      session,
      sampleBuffer: sample,
      flags: [],
      infoFlagsOut: &infoFlags
    ) { [weak self] status, _, imageBuffer, _, _ in
      guard status == noErr, let imageBuffer = imageBuffer, let self = self else { return }
      self.texture.update(imageBuffer)
      self.registry?.textureFrameAvailable(self.id)
    }
  }
}
