import COnnxRuntime
import Foundation

/// Haas-ja-v1.5-jojonki-int8 のストリーミング用エンコーダー。
/// モデルの入力形状は可変なので、各ステップで実際に届いたフレームだけを渡す。
final class WhisperEncoder {
    private let api: OrtApi
    private var environment: OpaquePointer?
    private var session: OpaquePointer?
    private var allocator: UnsafeMutablePointer<OrtAllocator>?

    init(url: URL) throws {
        guard let runtime = OrtGetApiBase().pointee.GetApi(UInt32(ORT_API_VERSION)) else {
            throw HaasError.unsupported("ONNX Runtime API")
        }
        api = runtime.pointee
        try check(api.CreateEnv(ORT_LOGGING_LEVEL_ERROR, "KoeTane", &environment))
        try check(api.GetAllocatorWithDefaultOptions(&allocator))
        var options: OpaquePointer?
        try check(api.CreateSessionOptions(&options))
        defer { api.ReleaseSessionOptions(options) }
        try check(api.SetIntraOpNumThreads(options, 4))
        // 録音中に次の入力を待つ間は CPU を空ける。
        try check(api.AddSessionConfigEntry(options, "session.intra_op.allow_spinning", "0"))
        try check(api.CreateSession(environment, url.path, options, &session))
    }

    deinit {
        api.ReleaseSession(session)
        api.ReleaseEnv(environment)
    }

    private func check(_ status: OpaquePointer?) throws {
        guard let status else { return }
        defer { api.ReleaseStatus(status) }
        throw HaasError.loadFailed(api.GetErrorMessage(status).map { String(cString: $0) } ?? "ONNX Runtime")
    }

    func encode(mel: [Float], frames: Int, left: Int, chunk: Int, right: Int, offset: Int) throws
        -> (projected: [Float], frames: Int) {
        guard frames > 0, frames <= 672, mel.count == 128 * frames,
              chunk > 0, right >= 4, left >= 0, offset >= 0 else {
            throw HaasError.invalidInput("Haas streaming input")
        }
        let count = (frames + 7) / 8
        let time = Int64(count)
        let mask = attentionMask(count: count, left: left, chunk: chunk, right: right, offset: offset)
        let names: [StaticString] = ["mel", "attn_mask", "speaker_embedding", "speaker_weight"]
        let outputs: [StaticString] = ["encoded_projected"]
        var inputs: [OpaquePointer?] = []
        defer { inputs.forEach { api.ReleaseValue($0) } }
        inputs.append(try tensor([1, 128, Int64(frames)], mel))
        inputs.append(try tensor([1, 1, time, time], mask))
        inputs.append(try tensor([1, 192], [Float](repeating: 0, count: 192)))
        inputs.append(try tensor([1], [0]))
        var projected = try tensor([1, time, 640])
        defer { api.ReleaseValue(projected) }
        try check(api.Run(session, nil, names.map(cString), inputs, inputs.count,
                          outputs.map(cString), outputs.count, &projected))
        var data: UnsafeMutableRawPointer?
        try check(api.GetTensorMutableData(projected, &data))
        guard let data else { throw HaasError.invalidInput("Haas encoder output") }
        let buffer = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count * 640)
        return (Array(buffer), count)
    }

    private func cString(_ name: StaticString) -> UnsafePointer<CChar>? {
        UnsafeRawPointer(name.utf8Start).assumingMemoryBound(to: CChar.self)
    }

    private func tensor(_ shape: [Int64], _ values: [Float]? = nil) throws -> OpaquePointer? {
        var value: OpaquePointer?
        try check(api.CreateTensorAsOrtValue(allocator, shape, shape.count,
                                             ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &value))
        if let values {
            var data: UnsafeMutableRawPointer?
            do {
                try check(api.GetTensorMutableData(value, &data))
                values.withUnsafeBytes { data?.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            } catch {
                api.ReleaseValue(value)
                throw error
            }
        }
        return value
    }

    /// チャンクの境界に合わせて前後の参照範囲を制限する。
    private func attentionMask(count: Int, left: Int, chunk: Int, right: Int, offset: Int) -> [Float] {
        let remainder = offset % chunk
        var mask = [Float](repeating: -1e9, count: count * count)
        for row in 0..<count {
            let first = row < remainder ? remainder - chunk : (row - remainder) / chunk * chunk + remainder
            for column in max(0, first - left)..<min(count, first + chunk + right) {
                mask[row * count + column] = 0
            }
        }
        return mask
    }
}
