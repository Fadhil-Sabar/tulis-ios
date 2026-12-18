import Foundation

enum Deflate {
  enum Error: Swift.Error { case invalid, limit }

  static func decode(_ data: Data, maxOutput: Int) throws -> Data {
    var bits = BitReader(data: data)
    var output = Data()
    var final = false
    while !final {
      final = try bits.read(1) == 1
      let type = try bits.read(2)
      if type == 0 {
        bits.align()
        let length = Int(try bits.read(16))
        let inverse = UInt16(try bits.read(16))
        guard UInt16(length) ^ inverse == 0xffff else { throw Error.invalid }
        for _ in 0..<length {
          output.append(UInt8(try bits.read(8)))
          if output.count > maxOutput { throw Error.limit }
        }
      } else if type == 1 || type == 2 {
        let trees: (Huffman, Huffman) = type == 1 ? fixedTrees() : try dynamicTrees(&bits)
        while true {
          let symbol = try trees.0.symbol(&bits)
          if symbol < 256 {
            output.append(UInt8(symbol))
            if output.count > maxOutput { throw Error.limit }
            continue
          }
          if symbol == 256 { break }
          guard symbol >= 257 && symbol <= 285 else { throw Error.invalid }
          let li = symbol - 257
          let length = lengthBases[li] + Int(try bits.read(lengthExtra[li]))
          let ds = try trees.1.symbol(&bits)
          guard ds >= 0 && ds < distanceBases.count else { throw Error.invalid }
          let distance = distanceBases[ds] + Int(try bits.read(distanceExtra[ds]))
          guard distance > 0 && distance <= output.count else { throw Error.invalid }
          for _ in 0..<length {
            output.append(output[output.count - distance])
            if output.count > maxOutput { throw Error.limit }
          }
        }
      } else {
        throw Error.invalid
      }
    }
    return output
  }

  private static let lengthBases = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131,
    163, 195, 227, 258,
  ]
  private static let lengthExtra = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
  ]
  private static let distanceBases = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049,
    3073, 4097, 6145, 8193, 12289, 16385, 24577,
  ]
  private static let distanceExtra = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13,
    13,
  ]

  private static func fixedTrees() -> (Huffman, Huffman) {
    var lengths = Array(repeating: 0, count: 288)
    for i in 0...143 { lengths[i] = 8 }
    for i in 144...255 { lengths[i] = 9 }
    for i in 256...279 { lengths[i] = 7 }
    for i in 280...287 { lengths[i] = 8 }
    return (Huffman(lengths), Huffman(Array(repeating: 5, count: 32)))
  }

  private static func dynamicTrees(_ bits: inout BitReader) throws -> (Huffman, Huffman) {
    let literalCount = Int(try bits.read(5)) + 257
    let distanceCount = Int(try bits.read(5)) + 1
    let codeCount = Int(try bits.read(4)) + 4
    guard literalCount <= 286, distanceCount <= 32 else { throw Error.invalid }
    let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
    var codeLengths = Array(repeating: 0, count: 19)
    for i in 0..<codeCount { codeLengths[order[i]] = Int(try bits.read(3)) }
    let tree = Huffman(codeLengths)
    var all = [Int]()
    all.reserveCapacity(literalCount + distanceCount)
    while all.count < literalCount + distanceCount {
      let symbol = try tree.symbol(&bits)
      if symbol <= 15 {
        all.append(symbol)
      } else if symbol == 16 {
        guard let previous = all.last else { throw Error.invalid }
        let n = Int(try bits.read(2)) + 3
        all.append(contentsOf: Array(repeating: previous, count: n))
      } else if symbol == 17 {
        let n = Int(try bits.read(3)) + 3
        all.append(contentsOf: Array(repeating: 0, count: n))
      } else if symbol == 18 {
        let n = Int(try bits.read(7)) + 11
        all.append(contentsOf: Array(repeating: 0, count: n))
      } else {
        throw Error.invalid
      }
      if all.count > literalCount + distanceCount { throw Error.invalid }
    }
    return (
      Huffman(Array(all[0..<literalCount])),
      Huffman(Array(all[literalCount..<literalCount + distanceCount]))
    )
  }
}

private struct BitReader {
  let data: Data
  var offset = 0
  var buffer: UInt32 = 0
  var count = 0
  mutating func read(_ bits: Int) throws -> UInt32 {
    guard bits >= 0 && bits <= 16 else { throw Deflate.Error.invalid }
    while count < bits {
      guard offset < data.count else { throw Deflate.Error.invalid }
      buffer |= UInt32(data[offset]) << UInt32(count)
      offset += 1
      count += 8
    }
    let mask = bits == 0 ? 0 : (UInt32(1) << UInt32(bits)) - 1
    let value = buffer & mask
    buffer >>= UInt32(bits)
    count -= bits
    return value
  }
  mutating func align() {
    buffer = 0
    count = 0
  }
}

private struct Huffman {
  private var byLength: [[(UInt32, Int)]]
  init(_ lengths: [Int]) {
    byLength = Array(repeating: [], count: 16)
    var counts = Array(repeating: 0, count: 16)
    for length in lengths where length > 0 && length < 16 { counts[length] += 1 }
    var next = Array(repeating: 0, count: 16)
    var code = 0
    for length in 1..<16 {
      code = (code + counts[length - 1]) << 1
      next[length] = code
    }
    for (symbol, length) in lengths.enumerated() where length > 0 && length < 16 {
      byLength[length].append((reverse(next[length], length), symbol))
      next[length] += 1
    }
  }
  func symbol(_ bits: inout BitReader) throws -> Int {
    var code: UInt32 = 0
    for length in 1..<16 {
      code |= try bits.read(1) << UInt32(length - 1)
      if let pair = byLength[length].first(where: { $0.0 == code }) { return pair.1 }
    }
    throw Deflate.Error.invalid
  }
  private func reverse(_ code: Int, _ length: Int) -> UInt32 {
    var input = UInt32(code)
    var output: UInt32 = 0
    for _ in 0..<length {
      output = output << 1 | input & 1
      input >>= 1
    }
    return output
  }
}
