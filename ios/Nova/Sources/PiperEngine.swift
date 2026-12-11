import Foundation
import NovaCore

/// Wraps onnxruntime's C API directly (same reasoning as `KokoroEngine`) to
/// run a Piper VITS-family voice model. Port of piper-tts's
/// `phoneme_ids_to_audio`: `input`/`input_lengths`/`scales` ONNX tensors in,
/// a single `audio` output tensor out.
final class PiperEngine: @unchecked Sendable {
    enum EngineError: Error {
        case apiUnavailable
        case envCreationFailed
        case sessionCreationFailed
        case runFailed(String)
        case invalidOutput
    }

    private let api: OrtApi
    private let env: OpaquePointer
    private let session: OpaquePointer
    private let memoryInfo: OpaquePointer
    private let synthesizeLock = NSLock()

    init(modelPath: String) throws {
        guard let apiBasePtr = OrtGetApiBase() else { throw EngineError.apiUnavailable }
        let apiBase = apiBasePtr.pointee
        guard let getApi = apiBase.GetApi, let apiPtr = getApi(UInt32(ORT_API_VERSION)) else {
            throw EngineError.apiUnavailable
        }
        let api = apiPtr.pointee

        var envPtr: OpaquePointer?
        try Self.check(api.CreateEnv(ORT_LOGGING_LEVEL_WARNING, "nova-piper", &envPtr), api: api)
        guard let env = envPtr else { throw EngineError.envCreationFailed }

        var sessionOptions: OpaquePointer?
        try Self.check(api.CreateSessionOptions(&sessionOptions), api: api)
        defer { if let sessionOptions { api.ReleaseSessionOptions(sessionOptions) } }

        var sessionPtr: OpaquePointer?
        try Self.check(
            modelPath.withCString { api.CreateSession(env, $0, sessionOptions, &sessionPtr) },
            api: api
        )
        guard let session = sessionPtr else { throw EngineError.sessionCreationFailed }

        var memInfo: OpaquePointer?
        try Self.check(api.CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memInfo), api: api)
        guard let memInfo else { throw EngineError.envCreationFailed }

        self.api = api
        self.env = env
        self.session = session
        self.memoryInfo = memInfo
    }

    deinit {
        api.ReleaseMemoryInfo(memoryInfo)
        api.ReleaseSession(session)
        api.ReleaseEnv(env)
    }

    /// Runs inference for already-computed phoneme ids (see
    /// `PiperPhonemeIds.phonemesToIds`). Returns raw float32 samples at the
    /// voice config's sample rate (typically 22050Hz), unnormalized.
    func synthesize(phonemeIds: [Int], config: PiperConfig, speakerId: Int? = nil) throws -> [Float] {
        synthesizeLock.lock()
        defer { synthesizeLock.unlock() }
        var ids = phonemeIds.map { Int64($0) }
        var lengths: [Int64] = [Int64(ids.count)]
        var scales: [Float] = [config.noiseScale, config.lengthScale, config.noiseWScale]
        var sid: [Int64] = [Int64(speakerId ?? 0)]

        let idsShape: [Int64] = [1, Int64(ids.count)]
        let lengthsShape: [Int64] = [1]
        let scalesShape: [Int64] = [3]
        let sidShape: [Int64] = [1]

        let idsTensor = try copyTensor(ids, shape: idsShape, type: ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64)
        defer { api.ReleaseValue(idsTensor.value); idsTensor.storage.deallocate() }
        let lengthsTensor = try copyTensor(lengths, shape: lengthsShape, type: ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64)
        defer { api.ReleaseValue(lengthsTensor.value); lengthsTensor.storage.deallocate() }
        let scalesTensor = try copyTensor(scales, shape: scalesShape, type: ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT)
        defer { api.ReleaseValue(scalesTensor.value); scalesTensor.storage.deallocate() }

        let usesSpeakerId = config.numSpeakers > 1
        let sidTensor: (value: OpaquePointer, storage: UnsafeMutableRawPointer)?
        if usesSpeakerId {
            let made = try copyTensor(sid, shape: sidShape, type: ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64)
            sidTensor = made
        } else {
            sidTensor = nil
        }
        defer {
            if let sidTensor {
                api.ReleaseValue(sidTensor.value)
                sidTensor.storage.deallocate()
            }
        }
        var idsValue: OpaquePointer? = idsTensor.value
        var lengthsValue: OpaquePointer? = lengthsTensor.value
        var scalesValue: OpaquePointer? = scalesTensor.value
        var sidValue: OpaquePointer? = sidTensor?.value

        let inputNamePtr = strdup("input")
        let lengthsNamePtr = strdup("input_lengths")
        let scalesNamePtr = strdup("scales")
        let sidNamePtr = strdup("sid")
        let outputNamePtr = strdup("output")
        defer { [inputNamePtr, lengthsNamePtr, scalesNamePtr, sidNamePtr, outputNamePtr].forEach { free(UnsafeMutableRawPointer($0)) } }

        var inputNames: [UnsafePointer<CChar>?] = [UnsafePointer(inputNamePtr), UnsafePointer(lengthsNamePtr), UnsafePointer(scalesNamePtr)]
        var inputValues: [OpaquePointer?] = [idsValue, lengthsValue, scalesValue]
        if usesSpeakerId {
            inputNames.append(UnsafePointer(sidNamePtr))
            inputValues.append(sidValue)
        }
        var outputNames: [UnsafePointer<CChar>?] = [UnsafePointer(outputNamePtr)]
        var outputValues: [OpaquePointer?] = [nil]

        try Self.check(
            api.Run(session, nil, &inputNames, &inputValues, inputNames.count, &outputNames, 1, &outputValues),
            api: api
        )
        guard let output = outputValues[0] else { throw EngineError.invalidOutput }
        defer { api.ReleaseValue(output) }

        var dataPtr: UnsafeMutableRawPointer?
        try Self.check(api.GetTensorMutableData(output, &dataPtr), api: api)
        guard let dataPtr else { throw EngineError.invalidOutput }

        var typeInfo: OpaquePointer?
        try Self.check(api.GetTensorTypeAndShape(output, &typeInfo), api: api)
        defer { if let typeInfo { api.ReleaseTensorTypeAndShapeInfo(typeInfo) } }
        var elementCount: Int = 0
        try Self.check(api.GetTensorShapeElementCount(typeInfo, &elementCount), api: api)

        let floatPtr = dataPtr.bindMemory(to: Float.self, capacity: elementCount)
        return Array(UnsafeBufferPointer(start: floatPtr, count: elementCount))
    }

    private func copyTensor<T>(
        _ values: [T], shape: [Int64], type: ONNXTensorElementDataType
    ) throws -> (value: OpaquePointer, storage: UnsafeMutableRawPointer) {
        let byteCount = values.count * MemoryLayout<T>.stride
        guard byteCount > 0 else { throw EngineError.invalidOutput }
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: byteCount, alignment: max(MemoryLayout<T>.alignment, 16)
        )
        values.withUnsafeBytes { raw in
            storage.copyMemory(from: raw.baseAddress!, byteCount: raw.count)
        }
        var ortValue: OpaquePointer?
        do {
            try Self.check(
                api.CreateTensorWithDataAsOrtValue(
                    memoryInfo, storage, byteCount, shape, shape.count, type, &ortValue
                ),
                api: api
            )
        } catch {
            storage.deallocate()
            throw error
        }
        guard let ortValue else {
            storage.deallocate()
            throw EngineError.invalidOutput
        }
        return (ortValue, storage)
    }

    private static func check(_ status: OpaquePointer?, api: OrtApi) throws {
        guard let status else { return }
        let message = api.GetErrorMessage(status).map { String(cString: $0) } ?? "unknown error"
        api.ReleaseStatus(status)
        throw EngineError.runFailed(message)
    }
}
