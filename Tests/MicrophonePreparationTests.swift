import AVFoundation

@main
struct MicrophonePreparationTests {
    enum TestError: Error { case unavailable }

    @MainActor
    static func main() async {
        let preparation = MicrophonePreparation()
        let failed = await withCheckedContinuation { result in
            preparation.begin("unavailable", open: { _ in throw TestError.unavailable }) { outcome in
                guard case .failure(let error) = outcome else { fatalError("Expected an error") }
                result.resume(returning: error is TestError)
            }
        }
        precondition(failed)

        // 保留中の接続があとから成功しても録音を始めない。
        let gate = DispatchSemaphore(value: 0)
        let timedOut = await withCheckedContinuation { result in
            preparation.begin("slow", timeout: 0.02, open: { _ in
                gate.wait()
                return AVAudioEngine()
            }) { outcome in
                guard case .failure(let error) = outcome else { fatalError("Expected a timeout") }
                result.resume(returning: (error as NSError).code == 6)
            }
        }
        precondition(timedOut)
        gate.signal()

        preparation.begin("cancelled", open: { _ in AVAudioEngine() }) { _ in fatalError("Cancelled input started") }
        preparation.cancel()
        preparation.begin("old", open: { _ in AVAudioEngine() }) { _ in fatalError("Superseded input started") }
        let succeeded = await withCheckedContinuation { result in
            preparation.begin("", open: { uid in
                precondition(uid.isEmpty && !Thread.isMainThread)
                return AVAudioEngine()
            }) { outcome in
                result.resume(returning: (try? outcome.get()) != nil)
            }
        }
        precondition(succeeded)
        print("Microphone selection failure, timeout, cancellation, supersession and retry OK")
    }
}
