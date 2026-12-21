import AppKit
import AVFoundation

var words = VoiceTranscript()
words.update("最初の文章です。", start: 0, end: 0)
words.update("次の", start: 0, end: 0)
words.update("次の文章です。", start: 0, end: 0)
words.commit()
words.update("最後です。", start: 0, end: 0)
precondition(words.text == "最初の文章です。\n次の文章です。\n最後です。")
for rate in [44100, 48000, 16000] {
    let part = VoiceAudioPart(samples: Data(count: rate * 4), sampleRate: Double(rate))
    guard let output = part.resampled() else { fatalError("Conversion failed") }
    precondition(abs(output.count / 4 - 16000) < 64)
}
let settings = try JSONDecoder().decode(VoiceSettings.self, from: JSONEncoder().encode(VoiceSettings()))
precondition(settings.autoPaste && settings.model == "apple-ja")
print("Transcript and settings OK")

guard CommandLine.arguments.contains("--whisper") else { exit(0) }
guard WhisperTranscriber.isInstalled else { fatalError("Whisper のセットアップが必要です") }
let blank = VoiceAudioPart(samples: Data(count: 16000 * 4 * 3), sampleRate: 16000)
let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments.last!))
let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length))!
try file.read(into: buffer)
let data = Data(bytes: buffer.floatChannelData![0], count: Int(buffer.frameLength) * 4)
let speech = VoiceAudioPart(samples: data, sampleRate: file.processingFormat.sampleRate)
WhisperTranscriber.transcribe([blank], model: .whisperJapanese) { result in
    precondition(result == "")
    WhisperTranscriber.transcribe([speech], model: .whisperJapanese) { text in
        print(text ?? "No result")
        guard let text, text.contains("東京"), text.contains("北海道") else { exit(1) }
        print("Whisper OK")
        exit(0)
    }
}
RunLoop.main.run()
