import Foundation

#if canImport(CryptoKit)
  import CryptoKit
  private typealias SHA1 = Insecure.SHA1
#endif

public struct NotebookArchiveSummary: Equatable, Sendable {
  public let id: String
  public let title: String
  public let hash: String
  public let pageCount: Int
  public let folderPath: [(id: String, name: String)]

  public init(
    id: String, title: String, hash: String, pageCount: Int,
    folderPath: [(id: String, name: String)] = []
  ) {
    self.id = id
    self.title = title
    self.hash = hash
    self.pageCount = pageCount
    self.folderPath = folderPath
  }

  public static func == (lhs: NotebookArchiveSummary, rhs: NotebookArchiveSummary) -> Bool {
    lhs.id == rhs.id && lhs.title == rhs.title && lhs.hash == rhs.hash
      && lhs.pageCount == rhs.pageCount
      && lhs.folderPath.elementsEqual(rhs.folderPath) { $0.id == $1.id && $0.name == $1.name }
  }
}

public enum NotebookArchiveError: Error, Equatable, Sendable {
  case invalidEntry(String)
  case archiveTooLarge
  case tooManyEntries
  case incomplete
  case newerFormat
  case metadataMismatch
  case damagedPage(Int)
  case damagedImage
  case hashMismatch
  case unsupportedCompression
  case invalidArchive(String)
}

public enum NotebookArchive {
  public static let format = 3
  public static let hashPrefix = "v2:"
  public static let maxBytes: Int64 = 512 * 1024 * 1024
  public static let maxEntries = 5_000

  private static func readOptional(_ file: URL) throws -> Data? {
    do {
      return try Data(contentsOf: file, options: .mappedIfSafe)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  public static func contentHash(directory: URL) throws -> String {
    let metaURL = directory.appendingPathComponent("meta.json")
    let data = try Data(contentsOf: metaURL)
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw NotebookArchiveError.invalidArchive("meta.json")
    }
    let mode = object["mode"] as? String ?? ""
    let paperValue = object["paper"] as? String ?? ""
    let paper =
      ["PLAIN", "DOTS", "GRID", "LINES"].contains(paperValue)
      ? paperValue
      : (mode == "INFINITE" ? "DOTS" : "PLAIN")
    let spacingValue = (object["paperSpacing"] as? NSNumber)?.doubleValue ?? 28.0
    let spacing = min(max(spacingValue, 12.0), 120.0)
    let orientationValue = object["orientation"] as? String ?? ""
    let orientation =
      ["PORTRAIT", "LANDSCAPE"].contains(orientationValue) ? orientationValue : "PORTRAIT"
    let folderId = object["folderId"] as? String ?? ""
    let pageCount = (object["pageCount"] as? NSNumber)?.intValue ?? 0
    let title = object["title"] as? String ?? ""
    var digest = SHA256()
    let semantic =
      [
        "title=\(title)",
        "mode=\(mode)",
        "paper=\(paper)",
        "paperSpacing=\(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), spacing))",
        "orientation=\(orientation)",
        "folderId=\(folderId)",
        "pageCount=\(pageCount)",
      ].joined(separator: "\n") + "\n"
    digest.update(data: Data(semantic.utf8))
    guard pageCount > 0, pageCount <= maxEntries else {
      throw NotebookArchiveError.invalidArchive("pageCount")
    }
    for index in 0..<pageCount {
      let page = directory.appendingPathComponent("page_\(index).bin")
      if let bytes = try readOptional(page) {
        digest.update(data: bytes)
      } else {
        digest.update(data: Data("missing=\(index)\n".utf8))
      }
    }
    return hashPrefix + digest.finalize().map { String(format: "%02x", $0) }.joined()
  }

  public static func pack(
    directory: URL,
    folderPath: [(id: String, name: String)] = [],
    appVersion: String = "",
    to outputURL: URL
  ) throws {
    let metaURL = directory.appendingPathComponent("meta.json")
    let metaData = try Data(contentsOf: metaURL)
    guard let object = try JSONSerialization.jsonObject(with: metaData) as? [String: Any],
      let id = object["id"] as? String,
      let title = object["title"] as? String,
      let pageCount = (object["pageCount"] as? NSNumber)?.intValue,
      pageCount > 0, pageCount <= maxEntries
    else {
      throw NotebookArchiveError.invalidArchive("meta.json")
    }
    let refs = try referencedImages(directory: directory, pageCount: pageCount)
    let imageFiles = refs.sorted().map { directory.appendingPathComponent($0) }
    guard imageFiles.allSatisfy(validImage) else { throw NotebookArchiveError.damagedImage }
    let hasImages = !imageFiles.isEmpty
    var pathArray: [[String: String]] = []
    for item in folderPath { pathArray.append(["id": item.id, "name": item.name]) }
    let manifest: [String: Any] = [
      "format": hasImages ? format : 2,
      "pageCodec": hasImages ? 3 : 2,
      "app": appVersion,
      "id": id,
      "title": title,
      "hash": try contentHash(directory: directory),
      "pageCount": pageCount,
      "folderPath": pathArray,
    ]
    let manifestData = try JSONSerialization.data(withJSONObject: manifest)
    var files: [(String, Data)] = [("manifest.json", manifestData), ("meta.json", metaData)]
    if pageCount > 0 {
      for i in 0..<pageCount {
        let url = directory.appendingPathComponent("page_\(i).bin")
        if let data = try readOptional(url) { files.append((url.lastPathComponent, data)) }
      }
    }
    let thumbWebp = directory.appendingPathComponent("thumb.webp")
    let thumbPng = directory.appendingPathComponent("thumb.png")
    if let data = try? Data(contentsOf: thumbWebp) {
      files.append(("thumb.webp", data))
    } else if let data = try? Data(contentsOf: thumbPng) {
      files.append(("thumb.webp", data))
    }
    for file in imageFiles { files.append((file.lastPathComponent, try Data(contentsOf: file))) }
    try ZIPWriter.write(files: files, to: outputURL)
  }

  public static func pack(
    _ directory: URL, folderPath: [(id: String, name: String)] = [], appVersion: String = "",
    out: URL
  ) throws {
    try pack(directory: directory, folderPath: folderPath, appVersion: appVersion, to: out)
  }

  public static func readManifest(from archiveURL: URL) -> NotebookArchiveSummary? {
    guard let entries = try? ZIPReader.read(archiveURL), let data = entries["manifest.json"],
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let id = object["id"] as? String, let title = object["title"] as? String,
      let hash = object["hash"] as? String,
      let pageCount = (object["pageCount"] as? NSNumber)?.intValue
    else { return nil }
    return NotebookArchiveSummary(
      id: id, title: title, hash: hash, pageCount: pageCount,
      folderPath: folderPath(object["folderPath"]))
  }

  public static func unpack(from archiveURL: URL, to stagingURL: URL) throws
    -> NotebookArchiveSummary
  {
    guard !FileManager.default.fileExists(atPath: stagingURL.path) else {
      throw CocoaError(.fileWriteFileExists)
    }
    try FileManager.default.createDirectory(at: stagingURL, withIntermediateDirectories: true)
    do {
      let entries = try ZIPReader.read(archiveURL)
      guard let manifestData = entries["manifest.json"], let metaData = entries["meta.json"] else {
        throw NotebookArchiveError.incomplete
      }
      guard let manifest = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
        let meta = try JSONSerialization.jsonObject(with: metaData) as? [String: Any],
        let format = (manifest["format"] as? NSNumber)?.intValue, format <= Self.format
      else { throw NotebookArchiveError.newerFormat }
      guard let id = manifest["id"] as? String, let title = manifest["title"] as? String,
        let declaredHash = manifest["hash"] as? String,
        let pageCount = (manifest["pageCount"] as? NSNumber)?.intValue,
        pageCount > 0, pageCount <= maxEntries, let metaId = meta["id"] as? String,
        let metaCount = (meta["pageCount"] as? NSNumber)?.intValue,
        id == metaId, pageCount == metaCount
      else { throw NotebookArchiveError.metadataMismatch }
      for (name, data) in entries {
        if name.hasPrefix("page_") {
          guard let index = Int(name.dropFirst(5).dropLast(4)), (0..<pageCount).contains(index),
            name == "page_\(index).bin" else { throw NotebookArchiveError.invalidEntry(name) }
        }
        try data.write(to: stagingURL.appendingPathComponent(name), options: .atomic)
      }
      for i in 0..<pageCount {
        if let page = entries["page_\(i).bin"], !validPage(page) {
          throw NotebookArchiveError.damagedPage(i)
        }
      }
      let refs = try referencedImages(directory: stagingURL, pageCount: pageCount)
      for file in try imageFiles(in: stagingURL) {
        if !refs.contains(file.lastPathComponent) {
          try FileManager.default.removeItem(at: file)
        }
      }
      for name in refs {
        let file = stagingURL.appendingPathComponent(name)
        if !validImage(file) { throw NotebookArchiveError.damagedImage }
      }
      let hash = try contentHash(directory: stagingURL)
      if declaredHash.hasPrefix(hashPrefix) && declaredHash != hash {
        throw NotebookArchiveError.hashMismatch
      }
      return NotebookArchiveSummary(
        id: id, title: title, hash: hash, pageCount: pageCount,
        folderPath: folderPath(manifest["folderPath"]))
    } catch {
      try? FileManager.default.removeItem(at: stagingURL)
      throw error
    }
  }

  public static func unpack(_ archiveURL: URL, stagingURL: URL) throws -> NotebookArchiveSummary {
    try unpack(from: archiveURL, to: stagingURL)
  }

  private static func folderPath(_ value: Any?) -> [(id: String, name: String)] {
    guard let array = value as? [[String: Any]] else { return [] }
    return array.compactMap { item in
      guard let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
      return (id: id, name: name)
    }
  }

  private static func validPage(_ data: Data) -> Bool {
    guard data.count >= 5 else { return false }
    let magic = data.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    return magic == PageCodec.magic && [1, 2, 3].contains(Int(data[data.startIndex + 4]))
  }

  private static func imageFiles(in directory: URL) throws -> [URL] {
    let items = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil)
    return items.filter { validImageName($0.lastPathComponent) }
  }

  private static func validImage(_ url: URL) -> Bool {
    guard validImageName(url.lastPathComponent), let data = try? Data(contentsOf: url) else {
      return false
    }
    let expected = String(url.lastPathComponent.dropFirst(4).prefix(40))
    return SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined() == expected
  }

  private static func referencedImages(directory: URL, pageCount: Int) throws -> Set<String> {
    var names = Set<String>()
    for i in 0..<pageCount {
      guard let data = try readOptional(directory.appendingPathComponent("page_\(i).bin")) else {
        continue
      }
      let page = try PageCodec.decode(data)
      names.formUnion(page.images.map(\.name))
    }
    return names
  }
}

private enum ZIPWriter {
  static func write(files: [(String, Data)], to url: URL) throws {
    guard files.count <= NotebookArchive.maxEntries else {
      throw NotebookArchiveError.tooManyEntries
    }
    guard files.reduce(Int64(0), { $0 + Int64($1.1.count) }) <= NotebookArchive.maxBytes else {
      throw NotebookArchiveError.archiveTooLarge
    }
    var output = Data()
    var central: [(String, Data, UInt32, UInt32)] = []
    for (name, data) in files {
      guard
        name == "manifest.json" || name == "meta.json" || name == "thumb.webp"
          || name.range(of: "^page_[0-9]+\\.bin$", options: .regularExpression) != nil
          || validImageName(name)
      else { throw NotebookArchiveError.invalidEntry(name) }
      let nameData = Data(name.utf8)
      let offset = UInt32(output.count)
      let crc = CRC32.hash(data)
      output.appendLE(0x0403_4b50 as UInt32)
      output.appendLE(20 as UInt16)
      output.appendLE(0 as UInt16)
      output.appendLE(0 as UInt16)
      output.appendLE(0 as UInt16)
      output.appendLE(0 as UInt16)
      output.appendLE(crc)
      output.appendLE(UInt32(data.count))
      output.appendLE(UInt32(data.count))
      output.appendLE(UInt16(nameData.count))
      output.appendLE(0 as UInt16)
      output.append(nameData)
      output.append(data)
      central.append((name, data, offset, crc))
    }
    let centralOffset = UInt32(output.count)
    for (name, data, offset, crc) in central {
      let nameData = Data(name.utf8)
      output.appendLE(0x0201_4b50 as UInt32)
      output.appendLE(20 as UInt16)
      output.appendLE(20 as UInt16)
      output.appendLE(0 as UInt16)
      output.appendLE(0 as UInt16)
      output.appendLE(0 as UInt16)
      output.appendLE(0 as UInt16)
      output.appendLE(crc)
      output.appendLE(UInt32(data.count))
      output.appendLE(UInt32(data.count))
      output.appendLE(UInt16(nameData.count))
      output.appendLE(0 as UInt16)
      output.appendLE(0 as UInt16)
      output.appendLE(0 as UInt16)
      output.appendLE(0 as UInt16)
      output.appendLE(0 as UInt32)
      output.appendLE(offset)
      output.append(nameData)
    }
    let centralSize = UInt32(output.count) - centralOffset
    output.appendLE(0x0605_4b50 as UInt32)
    output.appendLE(0 as UInt16)
    output.appendLE(0 as UInt16)
    output.appendLE(UInt16(central.count))
    output.appendLE(UInt16(central.count))
    output.appendLE(centralSize)
    output.appendLE(centralOffset)
    output.appendLE(0 as UInt16)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try output.write(to: url, options: .atomic)
  }
}

private enum ZIPReader {
  static func read(_ url: URL) throws -> [String: Data] {
    if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
      let size = attrs[.size] as? NSNumber, size.int64Value > NotebookArchive.maxBytes + 65_557
    {
      throw NotebookArchiveError.archiveTooLarge
    }
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    guard data.count >= 22 else { throw NotebookArchiveError.invalidArchive("header") }
    let eocd = findEOCD(data)
    guard eocd >= 0, eocd + 22 <= data.count else {
      throw NotebookArchiveError.invalidArchive("central directory")
    }
    let count = Int(readLE16(data, eocd + 10))
    let centralSize = Int(readLE32(data, eocd + 12))
    let centralOffset = Int(readLE32(data, eocd + 16))
    guard count <= NotebookArchive.maxEntries, centralOffset >= 0, centralSize >= 0,
      centralOffset + centralSize <= eocd
    else { throw NotebookArchiveError.invalidArchive("central directory") }
    var totalBytes: Int64 = 0
    var cursor = centralOffset
    var result: [String: Data] = [:]
    for _ in 0..<count {
      guard cursor >= centralOffset, cursor + 46 <= centralOffset + centralSize,
        cursor + 46 <= data.count,
        readLE32(data, cursor) == 0x0201_4b50
      else { throw NotebookArchiveError.invalidArchive("entry") }
      let flags = readLE16(data, cursor + 8)
      let method = readLE16(data, cursor + 10)
      let compressed = Int(readLE32(data, cursor + 20))
      let uncompressed = Int(readLE32(data, cursor + 24))
      let nameLength = Int(readLE16(data, cursor + 28))
      let extraLength = Int(readLE16(data, cursor + 30))
      let commentLength = Int(readLE16(data, cursor + 32))
      let localOffset = Int(readLE32(data, cursor + 42))
      guard flags & ~0x0808 == 0 else {
        throw NotebookArchiveError.invalidArchive("encrypted entry")
      }
      guard method == 0 || method == 8 else { throw NotebookArchiveError.unsupportedCompression }
      guard compressed >= 0, uncompressed >= 0, uncompressed <= Int(NotebookArchive.maxBytes) else {
        throw NotebookArchiveError.archiveTooLarge
      }
      totalBytes += Int64(uncompressed)
      guard totalBytes <= NotebookArchive.maxBytes else {
        throw NotebookArchiveError.archiveTooLarge
      }
      guard cursor + 46 + nameLength + extraLength + commentLength <= data.count else {
        throw NotebookArchiveError.invalidArchive("entry bounds")
      }
      let nameData = data.subdata(in: (cursor + 46)..<(cursor + 46 + nameLength))
      guard let name = String(data: nameData, encoding: .utf8), validEntry(name),
        result[name] == nil
      else {
        throw NotebookArchiveError.invalidEntry(String(data: nameData, encoding: .utf8) ?? "")
      }
      guard localOffset + 30 <= data.count, readLE32(data, localOffset) == 0x0403_4b50 else {
        throw NotebookArchiveError.invalidArchive("local header")
      }
      let localNameLength = Int(readLE16(data, localOffset + 26))
      let localExtraLength = Int(readLE16(data, localOffset + 28))
      let start = localOffset + 30 + localNameLength + localExtraLength
      guard start + compressed <= centralOffset, localNameLength == nameLength,
        readLE16(data, localOffset + 8) == method, readLE16(data, localOffset + 6) == flags,
        data[(localOffset + 30)..<(localOffset + 30 + localNameLength)] == nameData else {
        throw NotebookArchiveError.invalidArchive("data bounds")
      }
      let compressedData = data.subdata(in: start..<(start + compressed))
      let bytes: Data
      if method == 0 {
        bytes = compressedData
      } else {
        bytes = try Deflate.decode(compressedData, maxOutput: uncompressed)
      }
      guard bytes.count == uncompressed else {
        throw NotebookArchiveError.invalidArchive("size mismatch")
      }
      guard CRC32.hash(bytes) == readLE32(data, cursor + 16) else {
        throw NotebookArchiveError.invalidArchive("crc mismatch")
      }
      result[name] = bytes
      cursor += 46 + nameLength + extraLength + commentLength
    }
    return result
  }
  private static func findEOCD(_ data: Data) -> Int {
    let start = max(0, data.count - 65_557)
    if data.count < 4 { return -1 }
    for i in stride(from: data.count - 22, through: start, by: -1) {
      if readLE32(data, i) == 0x0605_4b50 { return i }
    }
    return -1
  }
  private static func validEntry(_ name: String) -> Bool {
    name == "meta.json" || name == "manifest.json" || name == "thumb.webp"
      || name.range(of: "^page_[0-9]+\\.bin$", options: .regularExpression) != nil
      || validImageName(name)
  }
  private static func readLE16(_ data: Data, _ at: Int) -> UInt16 {
    UInt16(data[at]) | UInt16(data[at + 1]) << 8
  }
  private static func readLE32(_ data: Data, _ at: Int) -> UInt32 {
    UInt32(readLE16(data, at)) | UInt32(readLE16(data, at + 2)) << 16
  }
}

private func validImageName(_ name: String) -> Bool {
  name.utf8.count <= 49
    && name.range(of: #"^img_[0-9a-f]{40}\.(webp|png|jpg)\z"#, options: .regularExpression) != nil
}

extension Data {
  fileprivate mutating func appendLE(_ value: UInt16) {
    var v = value.littleEndian
    Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
  }
  fileprivate mutating func appendLE(_ value: UInt32) {
    var v = value.littleEndian
    Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
  }
}

private enum CRC32 {
  static func hash(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xffff_ffff
    for byte in data {
      crc ^= UInt32(byte)
      for _ in 0..<8 { crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1 }
    }
    return ~crc
  }
}

#if !canImport(CryptoKit)
  struct SHA256 {
    private var state: [UInt32] = [
      0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab,
      0x5be0_cd19,
    ]
    private var bytes: UInt64 = 0
    private var buffer = Data()
    private let constants: [UInt32] = [
      0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4,
      0xab1c_5ed5,
      0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7,
      0xc19b_f174,
      0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc,
      0x76f9_88da,
      0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351,
      0x1429_2967,
      0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e,
      0x9272_2c85,
      0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585,
      0x106a_a070,
      0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f,
      0x682e_6ff3,
      0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7,
      0xc671_78f2,
    ]
    mutating func update(data: Data) {
      bytes += UInt64(data.count)
      buffer.append(data)
      while buffer.count >= 64 {
        process(buffer.prefix(64))
        buffer.removeFirst(64)
      }
    }
    mutating func finalize() -> [UInt8] {
      let bitCount = bytes * 8
      buffer.append(0x80)
      while buffer.count % 64 != 56 { buffer.append(0) }
      var length = bitCount.bigEndian
      withUnsafeBytes(of: &length) { buffer.append(contentsOf: $0) }
      while !buffer.isEmpty {
        process(buffer.prefix(64))
        buffer.removeFirst(64)
      }
      return state.flatMap { value in
        [
          UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
          UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value),
        ]
      }
    }
    private mutating func process(_ chunk: Data.SubSequence) {
      var words = Array(repeating: UInt32(0), count: 64)
      for i in 0..<16 {
        let p = chunk.index(chunk.startIndex, offsetBy: i * 4)
        words[i] =
          UInt32(chunk[p]) << 24 | UInt32(chunk[p + 1]) << 16 | UInt32(chunk[p + 2]) << 8
          | UInt32(chunk[p + 3])
      }
      for i in 16..<64 {
        let x = words[i - 15]
        let y = words[i - 2]
        words[i] =
          (x.rotateRight(7) ^ x.rotateRight(18) ^ x >> 3) &+ words[i - 16] &+ words[i - 7]
          &+ (y.rotateRight(17) ^ y.rotateRight(19) ^ y >> 10)
      }
      var a = state[0]
      var b = state[1]
      var c = state[2]
      var d = state[3]
      var e = state[4]
      var f = state[5]
      var g = state[6]
      var h = state[7]
      for i in 0..<64 {
        let s1 = e.rotateRight(6) ^ e.rotateRight(11) ^ e.rotateRight(25)
        let ch = (e & f) ^ (~e & g)
        let t1 = h &+ s1 &+ ch &+ constants[i] &+ words[i]
        let s0 = a.rotateRight(2) ^ a.rotateRight(13) ^ a.rotateRight(22)
        let maj = (a & b) ^ (a & c) ^ (b & c)
        let t2 = s0 &+ maj
        h = g
        g = f
        f = e
        e = d &+ t1
        d = c
        c = b
        b = a
        a = t1 &+ t2
      }
      state[0] &+= a
      state[1] &+= b
      state[2] &+= c
      state[3] &+= d
      state[4] &+= e
      state[5] &+= f
      state[6] &+= g
      state[7] &+= h
    }
  }

  struct SHA1 {
    static func hash(data: Data) -> [UInt8] {
      var state: [UInt32] = [0x6745_2301, 0xefcd_ab89, 0x98ba_dcfe, 0x1032_5476, 0xc3d2_e1f0]
      var bytes = data
      let length = UInt64(bytes.count) * 8
      bytes.append(0x80)
      while bytes.count % 64 != 56 { bytes.append(0) }
      var big = length.bigEndian
      withUnsafeBytes(of: &big) { bytes.append(contentsOf: $0) }
      for offset in stride(from: 0, to: bytes.count, by: 64) {
        var w = Array(repeating: UInt32(0), count: 80)
        for i in 0..<16 {
          let p = offset + i * 4
          w[i] =
            UInt32(bytes[p]) << 24 | UInt32(bytes[p + 1]) << 16 | UInt32(bytes[p + 2]) << 8
            | UInt32(bytes[p + 3])
        }
        for i in 16..<80 { w[i] = (w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]).rotateLeft(1) }
        var a = state[0]
        var b = state[1]
        var c = state[2]
        var d = state[3]
        var e = state[4]
        for i in 0..<80 {
          let f: UInt32
          let k: UInt32
          if i < 20 {
            f = (b & c) | (~b & d)
            k = 0x5a82_7999
          } else if i < 40 {
            f = b ^ c ^ d
            k = 0x6ed9_eba1
          } else if i < 60 {
            f = (b & c) | (b & d) | (c & d)
            k = 0x8f1b_bcdc
          } else {
            f = b ^ c ^ d
            k = 0xca62_c1d6
          }
          let t = a.rotateLeft(5) &+ f &+ e &+ k &+ w[i]
          e = d
          d = c
          c = b.rotateLeft(30)
          b = a
          a = t
        }
        state[0] &+= a
        state[1] &+= b
        state[2] &+= c
        state[3] &+= d
        state[4] &+= e
      }
      return state.flatMap {
        [
          UInt8(truncatingIfNeeded: $0 >> 24), UInt8(truncatingIfNeeded: $0 >> 16),
          UInt8(truncatingIfNeeded: $0 >> 8), UInt8(truncatingIfNeeded: $0),
        ]
      }
    }
  }

  extension UInt32 {
    fileprivate func rotateRight(_ n: UInt32) -> UInt32 { (self >> n) | (self << (32 - n)) }
    fileprivate func rotateLeft(_ n: UInt32) -> UInt32 { (self << n) | (self >> (32 - n)) }
  }
#endif
