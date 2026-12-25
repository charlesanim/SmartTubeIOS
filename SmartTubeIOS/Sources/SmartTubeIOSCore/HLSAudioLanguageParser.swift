import Foundation

// MARK: - HLS Audio Language Parser

/// Extracts a quoted attribute value from an HLS tag line.
/// E.g. `extractQuotedHLSAttribute("LANGUAGE", from: "#EXT-X-MEDIA:LANGUAGE=\"en\"")` → `"en"`.
public func extractQuotedHLSAttribute(_ name: String, from line: String) -> String? {
    let prefix = "\(name)=\""
    guard let start = line.range(of: prefix) else { return nil }
    let afterQuote = line[start.upperBound...]
    guard let end = afterQuote.firstIndex(of: "\"") else { return nil }
    return String(afterQuote[afterQuote.startIndex..<end])
}

/// Decodes `YT-EXT-XTAGS`, a base64 protobuf that says, among other things, whether the audio is
/// "original" or "dubbed-auto". Only good for searching: it isn't clean text.
func decodedHLSAudioTags(in line: String) -> String? {
    guard let xtags = extractQuotedHLSAttribute("YT-EXT-XTAGS", from: line),
        let data = Data(base64Encoded: xtags + String(repeating: "=", count: (4 - xtags.count % 4) % 4))
    else { return nil }
    return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
}

/// Parses dubbed-audio language tracks from a YouTube HLS master manifest.
/// YouTube encodes dubbed languages in `#EXT-X-STREAM-INF` lines via a
/// non-standard `YT-EXT-AUDIO-CONTENT-ID` attribute, rather than the standard
/// `#EXT-X-MEDIA TYPE=AUDIO` approach. This function extracts one `AudioTrack`
/// per unique content ID and inserts a synthetic "Original" entry when the
/// original-audio variants carry no content ID.
///
/// Returns an array sorted: original first, then remaining tracks alphabetically.
public func parseHLSAudioLanguages(from manifest: String) -> [AudioTrack] {
    let lines = manifest.components(separatedBy: "\n")
    var seenContentIDs = Set<String>()
    var tracks: [AudioTrack] = []

    for line in lines {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("#EXT-X-STREAM-INF:"),
            trimmed.contains("YT-EXT-AUDIO-CONTENT-ID=")
        else { continue }

        guard let contentID = extractQuotedHLSAttribute("YT-EXT-AUDIO-CONTENT-ID", from: trimmed),
            !contentID.isEmpty, !seenContentIDs.contains(contentID)
        else { continue }
        seenContentIDs.insert(contentID)

        // Content ID format: "xx-XX.N" or "xx.N" → language code is everything before last "."
        let langCode: String
        if let dotIdx = contentID.lastIndex(of: ".") {
            langCode = String(contentID[contentID.startIndex..<dotIdx])
        } else {
            langCode = contentID
        }

        let tags = decodedHLSAudioTags(in: trimmed) ?? ""
        let isOriginal = tags.contains("original") && !tags.contains("dubbed")

        let name = Locale.current.localizedString(forLanguageCode: langCode) ?? langCode
        tracks.append(
            AudioTrack(
                id: contentID, name: name, languageCode: langCode,
                isOriginal: isOriginal, contentID: contentID))
    }

    // If dubbed tracks were found but none is marked isOriginal, the original-audio
    // variants carry no YT-EXT-AUDIO-CONTENT-ID — add a synthetic "Original" entry.
    // contentID=nil signals the proxy to keep variants with no CONTENT-ID attribute.
    if !tracks.isEmpty && !tracks.contains(where: \.isOriginal) {
        let synthetic = AudioTrack(
            id: "yt-original-audio", name: "Original",
            languageCode: "original", isOriginal: true,
            contentID: nil)
        tracks.insert(synthetic, at: 0)
    }

    return tracks.sorted { a, b in
        if a.isOriginal != b.isOriginal { return a.isOriginal }
        return a.name.localizedCompare(b.name) == .orderedAscending
    }
}
