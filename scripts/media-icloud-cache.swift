// Restore an initially online-only iCloud file's cache state after verified backup.
// This never removes the logical file or its cloud copy. The caller must supply
// its pre-hydration state and a matching full-readback backup receipt.
import Foundation

struct Receipt: Decodable {
    let sha256: String
    let byteSize: Int64
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 4, arguments[0] == "--restore-online-only" else {
    fail("Usage: media-icloud-cache --restore-online-only <source> <pre-hydration-state.json> <verified-receipt.json>")
}
let source = URL(fileURLWithPath: arguments[1]).standardizedFileURL
let stateURL = URL(fileURLWithPath: arguments[2])
let receiptURL = URL(fileURLWithPath: arguments[3])
do {
    let state = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any]
    guard state?["wasDataless"] as? Bool == true,
          state?["sourcePath"] as? String == source.path,
          let expectedSHA = state?["sha256"] as? String,
          let expectedModified = state?["sourceModificationTime"] as? Double,
          let expectedInode = state?["sourceInode"] as? NSNumber else {
        fail("Refusing cache cleanup without this exact source's pre-hydration state and verified content identity")
    }
    let receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: receiptURL))
    guard receipt.sha256 == expectedSHA, receipt.sha256.count == 64 else {
        fail("Backup receipt does not match this source's content identity")
    }
    let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
    guard (attributes[.size] as? NSNumber)?.int64Value == receipt.byteSize,
          (attributes[.systemFileNumber] as? NSNumber) == expectedInode,
          let modified = attributes[.modificationDate] as? Date,
          abs(modified.timeIntervalSince1970 - expectedModified) < 0.000001 else {
        fail("Source identity changed after backup")
    }
    let values = try source.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey])
    guard values.isUbiquitousItem == true, values.ubiquitousItemIsUploaded == true else {
        fail("Refusing cache cleanup: source is not confirmed fully uploaded to iCloud")
    }
    try FileManager.default.evictUbiquitousItem(at: source)
    let retained = try FileManager.default.attributesOfItem(atPath: source.path)
    guard (retained[.size] as? NSNumber)?.int64Value == receipt.byteSize else {
        fail("iCloud cache cleanup needs inspection: logical source file metadata was not retained")
    }
    print("Requested restoration of online-only cache state; cloud file retained")
} catch {
    fail("iCloud cache cleanup failed: \(error.localizedDescription)")
}
