import Foundation

/// 下载完成后向音频文件写入歌曲信息（对应 Android 版 jaudiotagger 的功能）。
/// 支持 MP3（ID3v2.3）与 FLAC（VORBIS_COMMENT + PICTURE）。
enum TagWriter {
    struct Metadata {
        var title: String
        var artist: String
        var album: String
        var lyrics: String?
        var coverJPEG: Data?
    }

    enum TagError: LocalizedError {
        case unsupportedFormat
        case corruptFile
        var errorDescription: String? {
            switch self {
            case .unsupportedFormat: return "不支持写入该格式的歌曲信息"
            case .corruptFile: return "文件损坏，无法写入歌曲信息"
            }
        }
    }

    /// 写入标签。`source` 为已下载文件，`destination` 为输出路径（可与 source 不同）。
    /// 不支持的格式直接复制文件。
    static func write(_ meta: Metadata, from source: URL, to destination: URL) throws {
        let ext = source.pathExtension.lowercased()
        switch ext {
        case "mp3":
            try writeID3(meta, from: source, to: destination)
        case "flac":
            try writeFLAC(meta, from: source, to: destination)
        default:
            if source != destination {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: source, to: destination)
            }
        }
    }

    // MARK: - MP3 / ID3v2.3

    private static func writeID3(_ meta: Metadata, from source: URL, to destination: URL) throws {
        var frames = Data()
        frames.append(textFrame("TIT2", meta.title))
        frames.append(textFrame("TPE1", meta.artist))
        frames.append(textFrame("TALB", meta.album))
        if let lyrics = meta.lyrics, !lyrics.isEmpty {
            var body = Data([0x01]) // UTF-16 with BOM
            body.append(contentsOf: Array("chi".utf8))
            body.append(utf16WithBOM("")) // content descriptor
            body.append(Data([0x00, 0x00]))
            body.append(utf16WithBOM(lyrics))
            frames.append(frame("USLT", body))
        }
        if let cover = meta.coverJPEG, !cover.isEmpty {
            var body = Data([0x00]) // ISO-8859-1 for description
            body.append(contentsOf: Array("image/jpeg".utf8))
            body.append(0x00)
            body.append(0x03) // front cover
            body.append(0x00) // empty description
            body.append(cover)
            frames.append(frame("APIC", body))
        }

        var header = Data("ID3".utf8)
        header.append(contentsOf: [0x03, 0x00, 0x00])
        header.append(syncsafe(UInt32(frames.count)))

        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let skip = try existingID3Size(input)

        let tmp = destination.appendingPathExtension("tmp")
        try? FileManager.default.removeItem(at: tmp)
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let output = try FileHandle(forWritingTo: tmp)
        output.write(header)
        output.write(frames)
        try input.seek(toOffset: skip)
        try copyRemainder(from: input, to: output)
        try output.close()

        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tmp, to: destination)
        if source != destination { try? FileManager.default.removeItem(at: source) }
    }

    private static func existingID3Size(_ handle: FileHandle) throws -> UInt64 {
        try handle.seek(toOffset: 0)
        guard let head = try handle.read(upToCount: 10), head.count == 10,
              head[0] == 0x49, head[1] == 0x44, head[2] == 0x33 else { return 0 }
        let flags = head[5]
        let size = (UInt32(head[6] & 0x7F) << 21) | (UInt32(head[7] & 0x7F) << 14) | (UInt32(head[8] & 0x7F) << 7) | UInt32(head[9] & 0x7F)
        var total = UInt64(size) + 10
        if flags & 0x10 != 0 { total += 10 } // footer
        return total
    }

    private static func textFrame(_ id: String, _ text: String) -> Data {
        var body = Data([0x01])
        body.append(utf16WithBOM(text))
        return frame(id, body)
    }

    private static func frame(_ id: String, _ body: Data) -> Data {
        var d = Data(id.utf8)
        let size = UInt32(body.count)
        d.append(contentsOf: [UInt8(size >> 24 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)])
        d.append(contentsOf: [0x00, 0x00])
        d.append(body)
        return d
    }

    private static func utf16WithBOM(_ text: String) -> Data {
        var d = Data([0xFF, 0xFE])
        for unit in text.utf16 {
            d.append(UInt8(unit & 0xFF))
            d.append(UInt8(unit >> 8))
        }
        return d
    }

    private static func syncsafe(_ value: UInt32) -> Data {
        Data([UInt8((value >> 21) & 0x7F), UInt8((value >> 14) & 0x7F), UInt8((value >> 7) & 0x7F), UInt8(value & 0x7F)])
    }

    // MARK: - FLAC

    private static func writeFLAC(_ meta: Metadata, from source: URL, to destination: URL) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard let magic = try input.read(upToCount: 4), magic == Data("fLaC".utf8) else {
            throw TagError.corruptFile
        }

        // 读取所有元数据块
        var keptBlocks: [(type: UInt8, body: Data)] = []
        var isLast = false
        while !isLast {
            guard let header = try input.read(upToCount: 4), header.count == 4 else { throw TagError.corruptFile }
            isLast = header[0] & 0x80 != 0
            let type = header[0] & 0x7F
            let length = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            let body = length > 0 ? (try input.read(upToCount: length) ?? Data()) : Data()
            guard body.count == length else { throw TagError.corruptFile }
            // 丢弃旧的 VORBIS_COMMENT(4)、PICTURE(6)、PADDING(1)
            if type != 4 && type != 6 && type != 1 {
                keptBlocks.append((type, body))
            }
        }
        let audioOffset = try input.offset()

        var blocks = keptBlocks
        blocks.append((4, vorbisComment(meta)))
        if let cover = meta.coverJPEG, !cover.isEmpty {
            blocks.append((6, pictureBlock(cover)))
        }
        blocks.append((1, Data(count: 4096))) // padding

        let tmp = destination.appendingPathExtension("tmp")
        try? FileManager.default.removeItem(at: tmp)
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let output = try FileHandle(forWritingTo: tmp)
        output.write(Data("fLaC".utf8))
        for (index, block) in blocks.enumerated() {
            var header = Data()
            let last: UInt8 = index == blocks.count - 1 ? 0x80 : 0
            header.append(last | block.type)
            let len = block.body.count
            header.append(contentsOf: [UInt8(len >> 16 & 0xFF), UInt8(len >> 8 & 0xFF), UInt8(len & 0xFF)])
            output.write(header)
            output.write(block.body)
        }
        try input.seek(toOffset: audioOffset)
        try copyRemainder(from: input, to: output)
        try output.close()

        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tmp, to: destination)
        if source != destination { try? FileManager.default.removeItem(at: source) }
    }

    private static func vorbisComment(_ meta: Metadata) -> Data {
        var comments: [String] = [
            "TITLE=\(meta.title)",
            "ARTIST=\(meta.artist)",
            "ALBUM=\(meta.album)",
        ]
        if let lyrics = meta.lyrics, !lyrics.isEmpty { comments.append("LYRICS=\(lyrics)") }
        let vendor = Data("FMusic iOS".utf8)
        var d = Data()
        d.append(le32(UInt32(vendor.count)))
        d.append(vendor)
        d.append(le32(UInt32(comments.count)))
        for c in comments {
            let bytes = Data(c.utf8)
            d.append(le32(UInt32(bytes.count)))
            d.append(bytes)
        }
        return d
    }

    private static func pictureBlock(_ jpeg: Data) -> Data {
        var d = Data()
        d.append(be32(3)) // front cover
        let mime = Data("image/jpeg".utf8)
        d.append(be32(UInt32(mime.count)))
        d.append(mime)
        d.append(be32(0)) // description length
        d.append(be32(0)) // width
        d.append(be32(0)) // height
        d.append(be32(0)) // depth
        d.append(be32(0)) // colors
        d.append(be32(UInt32(jpeg.count)))
        d.append(jpeg)
        return d
    }

    private static func le32(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24 & 0xFF)])
    }

    private static func be32(_ v: UInt32) -> Data {
        Data([UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)])
    }

    // MARK: - 通用

    private static func copyRemainder(from input: FileHandle, to output: FileHandle) throws {
        let chunk = 1 << 20
        while let data = try input.read(upToCount: chunk), !data.isEmpty {
            output.write(data)
        }
    }
}
