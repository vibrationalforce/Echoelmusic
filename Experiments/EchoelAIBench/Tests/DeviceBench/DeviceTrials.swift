import BenchCore
import Foundation
import XCTest

#if canImport(Darwin)
  import Darwin
  import CryptoKit
  import MLXLLM
  import MLXLMCommon
  #if canImport(FoundationModels)
    import FoundationModels
  #endif

  private typealias Generate = @Sendable () async throws -> Sample

  private struct Trial: Encodable {
    let phase: String
    let sample: Sample
    let decodeTokensPerSecond: Double?
    let processPeakBytes: Int?
  }

  private struct Report: Encodable {
    let device: String
    let os: String
    let xcode: String
    let backend: String
    let model: String
    let revision: String
    let quantization: String
    let prompt = Fixture.prompt
    let outputLimit = Fixture.limit
    var loadMs: Double?
    var trials: [Trial] = []
    var failures = 0
    var failureFraction: Double?
    var cancelMs: Double?
    var cancelOutcome: String?
  }

  private func hardware() -> String {
    #if os(macOS)
      let key = "hw.model"
    #else
      let key = "hw.machine"
    #endif
    var size = 0
    guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 1 else { return "unknown" }
    var name = [CChar](repeating: 0, count: size)
    guard sysctlbyname(key, &name, &size, nil, 0) == 0 else { return "unknown" }
    return String(
      decoding: name.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
  }

  private func processPeak() -> Int? {
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
    return Int(usage.ru_maxrss)
  }

  private func mlxSample(_ container: ModelContainer) async throws -> Sample {
    let start = ContinuousClock.now
    return try await container.perform { context in
      let input = try await context.processor.prepare(input: UserInput(prompt: Fixture.prompt))
      try Task.checkCancellation()
      var ids: [Int] = []
      var first: Double?
      var last: Double?
      let parameters = GenerateParameters(maxTokens: Fixture.limit, temperature: 0)
      _ = try MLXLMCommon.generate(input: input, parameters: parameters, context: context) {
        (token: Int) in
        if Task.isCancelled { return .stop }
        last = milliseconds(since: start)
        if ids.isEmpty { first = last }
        ids.append(token)
        return .more
      }
      try Task.checkCancellation()
      let text = context.tokenizer.decode(tokens: ids)
      let elapsed = milliseconds(since: start)
      return Sample(
        firstTokenMs: first, lastTokenMs: last, generatedTokens: ids.count, elapsedMs: elapsed,
        result: Fixture.matches(text) ? "valid" : "invalid")
    }
  }

  #if canImport(FoundationModels)
    @available(macOS 26, iOS 26, *)
    private func appleSample() async throws -> Sample {
      let start = ContinuousClock.now
      let session = LanguageModelSession()
      let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: Fixture.limit)
      var text = ""
      var first: Double?
      for try await snapshot in session.streamResponse(to: Fixture.prompt, options: options) {
        try Task.checkCancellation()
        text = snapshot.content
        if first == nil, !text.isEmpty { first = milliseconds(since: start) }
      }
      try Task.checkCancellation()
      let elapsed = milliseconds(since: start)
      return Sample(
        firstTextMs: first, elapsedMs: elapsed, result: Fixture.matches(text) ? "valid" : "invalid")
    }
  #endif

  /// Check before timing. Only these files may affect loading. Git blob IDs identify metadata;
  /// the large LFS object has its own SHA-256. No download is part of the test.
  private func checkSnapshot(_ folder: URL) throws {
    let blobs = [
      "config.json": "e3c0e76e4e54c951f36d49e3042347b58382136e",
      "tokenizer.json": "d24314ef7f0afd1b678c2e24c767e19f24f86b0e",
      "tokenizer_config.json": "482ccbc1096b0e9400e86e33f189681c2aebdab9",
      "model.safetensors.index.json": "8831428421e282132532f717fcaba43f8c7f5445",
      "added_tokens.json": "482ced4679301bf287ebb310bdd1790eb4514232",
      "merges.txt": "31349551d90c7606f325fe0f11bbb8bd5fa0d7c7",
      "special_tokens_map.json": "ac23c0aaa2434523c494330aeb79c58395378103",
      "vocab.json": "4783fe10ac3adce15ac8f358ef5462739852c569",
    ]
    let manager = FileManager.default
    let files = Set(try manager.contentsOfDirectory(atPath: folder.path))
      .subtracting(["README.md", ".gitattributes", "LICENSE", ".DS_Store"])
    guard files == Set(blobs.keys).union(["model.safetensors"]) else { throw Issue.snapshot }
    for file in files {
      let url = folder.appendingPathComponent(file)
      let info = try url.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
      ])
      guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize else {
        throw Issue.snapshot
      }
      if let expected = blobs[file] {
        guard size <= 8_000_000 else { throw Issue.snapshot }
        var hash = Insecure.SHA1()
        hash.update(data: Data("blob \(size)\0".utf8))
        hash.update(data: try Data(contentsOf: url))
        guard hex(hash.finalize()) == expected else { throw Issue.snapshot }
      } else {
        guard size == 278_064_920 else { throw Issue.snapshot }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
          hash.update(data: data)
        }
        guard
          hex(hash.finalize()) == "ddffab9cbc7bf6dde941c6724841eeca8981fcfa81ca20ff8efff1396326d153"
        else { throw Issue.snapshot }
      }
    }
  }

  private enum Issue: Error { case snapshot, configuration }
  private func hex(_ digest: some Sequence<UInt8>) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
  }
#endif

final class DeviceTrials: XCTestCase {
  func testPhysicalDevice() async throws {
    #if canImport(Darwin) && arch(arm64) && !targetEnvironment(simulator)
      let env = ProcessInfo.processInfo.environment
      guard let backend = env["ECHOELAI_BENCH"], !backend.isEmpty else {
        throw XCTSkip("Set ECHOELAI_BENCH to apple or mlx for a physical device trial.")
      }
      guard ["apple", "mlx"].contains(backend), let xcode = env["ECHOELAI_XCODE"], !xcode.isEmpty
      else { throw Issue.configuration }
      let mlx = backend == "mlx"
      var report = Report(
        device: hardware(), os: ProcessInfo.processInfo.operatingSystemVersionString,
        xcode: xcode, backend: backend, model: mlx ? Fixture.model : "SystemLanguageModel.default",
        revision: mlx ? Fixture.revision : "system-managed",
        quantization: mlx ? "4-bit, group 64" : "undisclosed")
      let generate: Generate
      if mlx {
        let docs = try FileManager.default.url(
          for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        let folder = docs.appendingPathComponent("EchoelAIBench").appendingPathComponent(
          Fixture.revision)
        guard FileManager.default.fileExists(atPath: folder.path) else {
          throw XCTSkip("Local Qwen snapshot is absent.")
        }
        try checkSnapshot(folder)
        let start = ContinuousClock.now
        let model = try await LLMModelFactory.shared.loadContainer(
          hub: .init(useOfflineMode: true),
          configuration: .init(directory: folder))
        report.loadMs = milliseconds(since: start)
        generate = { try await mlxSample(model) }
      } else {
        #if canImport(FoundationModels)
          guard #available(iOS 26, macOS 26, *) else {
            throw XCTSkip("Foundation Models requires OS 26.")
          }
          guard case .available = SystemLanguageModel.default.availability else {
            throw XCTSkip("System model unavailable.")
          }
          generate = { try await appleSample() }
        #else
          throw XCTSkip("SDK has no Foundation Models.")
        #endif
      }

      for index in 0..<6 {
        let start = ContinuousClock.now
        let sample: Sample
        do { sample = try await generate() } catch is CancellationError {
          throw CancellationError()
        } catch { sample = Sample(elapsedMs: milliseconds(since: start), result: "error") }
        if sample.result != "valid" { report.failures += 1 }
        report.trials.append(
          Trial(
            phase: index == 0 ? "process-cold" : "warm", sample: sample,
            decodeTokensPerSecond: sample.decodeTokensPerSecond, processPeakBytes: processPeak()))
      }
      report.failureFraction = Double(report.failures) / Double(report.trials.count)
      let task = Task { () -> (String, ContinuousClock.Instant) in
        do {
          _ = try await generate()
          return ("completed", .now)
        } catch is CancellationError { return ("cancelled", .now) } catch {
          return ("provider error", .now)
        }
      }
      defer { task.cancel() }
      try await Task.sleep(for: .milliseconds(100))
      let cancel = ContinuousClock.now
      task.cancel()
      let (outcome, finished) = await task.value
      if finished < cancel {
        report.cancelOutcome = "finished before cancellation"
      } else {
        report.cancelOutcome = outcome
        let time = cancel.duration(to: finished).components
        report.cancelMs = Double(time.seconds) * 1_000 + Double(time.attoseconds) / 1e15
      }
      let attachment = XCTAttachment(
        data: try JSONEncoder().encode(report), uniformTypeIdentifier: "public.json")
      attachment.name = "EchoelAI-\(backend).json"
      attachment.lifetime = .keepAlways
      add(attachment)
    #else
      throw XCTSkip("Physical Apple Silicon hardware required; no simulator or Linux metrics.")
    #endif
  }
}
