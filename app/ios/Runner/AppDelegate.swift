import AVFoundation
import Flutter
import PushKit
import UIKit
import flutter_callkit_incoming

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, PKPushRegistryDelegate {
  private let ringtoneChannelName = "com.example.zymo_call/ringtone"
  private var voipRegistry: PKPushRegistry?
  private var audioPlayer: AVAudioPlayer?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    setupVoipPushRegistry()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: ringtoneChannelName,
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "startOutgoing":
        self?.startTone(isIncoming: false)
        result(nil)
      case "startIncoming":
        self?.startTone(isIncoming: true)
        result(nil)
      case "stop":
        self?.stopTone()
        result(nil)
      case "setKeepScreenOn":
        let enabled = (call.arguments as? Bool) ?? false
        DispatchQueue.main.async {
          UIApplication.shared.isIdleTimerDisabled = enabled
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // MARK: - Apple PushKit (VoIP) for Background/Terminated Wake-Up

  private func setupVoipPushRegistry() {
    let registry = PKPushRegistry(queue: .main)
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
    voipRegistry = registry
  }

  func pushRegistry(
    _ registry: PKPushRegistry,
    didUpdate credentials: PKPushCredentials,
    for type: PKPushType
  ) {
    guard type == .voIP else { return }
    let token = credentials.token.map { String(format: "%02x", $0) }.joined()
    SwiftFlutterCallkitIncomingPlugin.sharedInstance?.setDevicePushTokenVoIP(token)
  }

  func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
    guard type == .voIP else { return }
    SwiftFlutterCallkitIncomingPlugin.sharedInstance?.setDevicePushTokenVoIP("")
  }

  func pushRegistry(
    _ registry: PKPushRegistry,
    didReceiveIncomingPushWith payload: PKPushPayload,
    for type: PKPushType,
    completion: @escaping () -> Void
  ) {
    guard type == .voIP else {
      completion()
      return
    }

    let dict = payload.dictionaryPayload
    let callUuid = (dict["callUuid"] as? String) ?? (dict["id"] as? String) ?? UUID().uuidString
    let callerId = (dict["callerId"] as? String) ?? (dict["handle"] as? String) ?? "Unknown"
    let roomId = (dict["roomId"] as? String) ?? ""
    let callType = (dict["callType"] as? String) ?? "video"
    let isVideo = callType != "audio"
    let pushType = (dict["type"] as? String) ?? "incoming_call"

    if pushType == "call_cancelled" {
      let endData = flutter_callkit_incoming.Data(
        id: callUuid,
        nameCaller: "ID \(callerId)",
        handle: callerId,
        type: isVideo ? 1 : 0
      )
      SwiftFlutterCallkitIncomingPlugin.sharedInstance?.endCall(endData)
      completion()
      return
    }

    let data = flutter_callkit_incoming.Data(
      id: callUuid,
      nameCaller: "ID \(callerId)",
      handle: callerId,
      type: isVideo ? 1 : 0
    )
    data.extra = [
      "callUuid": callUuid,
      "callerId": callerId,
      "roomId": roomId,
      "callType": callType,
    ]
    data.supportsVideo = isVideo

    SwiftFlutterCallkitIncomingPlugin.sharedInstance?.showCallkitIncoming(
      data,
      fromPushKit: true
    ) {
      completion()
    }
  }

  // MARK: - In-Memory WAV Ringback / Ringtone Player

  private func startTone(isIncoming: Bool) {
    stopTone()
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      try session.setActive(true)

      let wavData = isIncoming ? buildIncomingRingtoneWav() : buildOutgoingRingbackWav()
      let player = try AVAudioPlayer(data: wavData)
      player.numberOfLoops = -1
      player.prepareToPlay()
      player.play()
      audioPlayer = player
    } catch {
      stopTone()
    }
  }

  private func stopTone() {
    audioPlayer?.stop()
    audioPlayer = nil
  }

  private func buildOutgoingRingbackWav() -> Foundation.Data {
    let sampleRate = 22050
    let totalSamples = Int(Double(sampleRate) * 3.6)
    var samples = [Int16](repeating: 0, count: totalSamples)
    mixToneBurst(
      buffer: &samples,
      sampleRate: sampleRate,
      freqs: [440.0, 480.0],
      startSec: 0.0,
      durationSec: 1.4,
      amplitude: 0.25
    )
    return encodeWav(samples: samples, sampleRate: sampleRate)
  }

  private func buildIncomingRingtoneWav() -> Foundation.Data {
    let sampleRate = 22050
    let totalSamples = Int(Double(sampleRate) * 2.3)
    var samples = [Int16](repeating: 0, count: totalSamples)
    mixToneBurst(buffer: &samples, sampleRate: sampleRate, freqs: [587.33, 880.0], startSec: 0.0, durationSec: 0.22, amplitude: 0.45)
    mixToneBurst(buffer: &samples, sampleRate: sampleRate, freqs: [783.99, 1174.66], startSec: 0.24, durationSec: 0.28, amplitude: 0.45)
    mixToneBurst(buffer: &samples, sampleRate: sampleRate, freqs: [587.33, 880.0], startSec: 0.65, durationSec: 0.22, amplitude: 0.45)
    mixToneBurst(buffer: &samples, sampleRate: sampleRate, freqs: [783.99, 1174.66], startSec: 0.89, durationSec: 0.32, amplitude: 0.45)
    return encodeWav(samples: samples, sampleRate: sampleRate)
  }

  private func mixToneBurst(
    buffer: inout [Int16],
    sampleRate: Int,
    freqs: [Double],
    startSec: Double,
    durationSec: Double,
    amplitude: Double
  ) {
    let startIdx = max(0, Int(startSec * Double(sampleRate)))
    let count = Int(durationSec * Double(sampleRate))
    let endIdx = min(buffer.count, startIdx + count)
    let fadeSamples = max(1, Int(0.015 * Double(sampleRate)))

    for i in startIdx..<endIdx {
      let local = i - startIdx
      let remain = endIdx - 1 - i
      let env: Double
      if local < fadeSamples {
        env = Double(local) / Double(fadeSamples)
      } else if remain < fadeSamples {
        env = Double(remain) / Double(fadeSamples)
      } else {
        env = 1.0
      }

      let t = Double(local) / Double(sampleRate)
      var sum = 0.0
      for f in freqs {
        sum += sin(2.0 * Double.pi * f * t)
      }
      let normalized = (sum / Double(freqs.count)) * amplitude * env
      let clamped = max(-1.0, min(1.0, normalized))
      buffer[i] = Int16(clamped * Double(Int16.max))
    }
  }

  private func encodeWav(samples: [Int16], sampleRate: Int) -> Foundation.Data {
    let dataSize = UInt32(samples.count * 2)
    var data = Foundation.Data(capacity: 44 + Int(dataSize))

    func appendUInt32(_ value: UInt32) {
      var v = value.littleEndian
      data.append(Foundation.Data(bytes: &v, count: 4))
    }
    func appendUInt16(_ value: UInt16) {
      var v = value.littleEndian
      data.append(Foundation.Data(bytes: &v, count: 2))
    }

    data.append("RIFF".data(using: .ascii)!)
    appendUInt32(36 + dataSize)
    data.append("WAVE".data(using: .ascii)!)
    data.append("fmt ".data(using: .ascii)!)
    appendUInt32(16)
    appendUInt16(1) // PCM
    appendUInt16(1) // Mono
    appendUInt32(UInt32(sampleRate))
    appendUInt32(UInt32(sampleRate * 2))
    appendUInt16(2)
    appendUInt16(16)
    data.append("data".data(using: .ascii)!)
    appendUInt32(dataSize)

    samples.withUnsafeBufferPointer { ptr in
      if let baseAddress = ptr.baseAddress {
        data.append(UnsafeBufferPointer(start: baseAddress, count: samples.count))
      }
    }
    return data
  }
}
