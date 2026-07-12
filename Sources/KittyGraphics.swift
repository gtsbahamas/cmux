import Foundation

/// Kitty graphics protocol (inline image) byte-sequence builder.
///
/// Extracted from `CLI/cmux.swift`'s `CMUXCLI.kittyGraphicsSequence` so it can
/// be compiled into both the app target (`GhosttyTabs`, letting
/// `cmuxTests` reach it via `@testable import cmux`) and the `cmux-cli`
/// target (where `cmux icat` actually emits the sequence to stdout). The two
/// targets compile separate copies of this file; that is expected and
/// correct — there is no link-time sharing between an app target and a
/// command-line tool target in this project.
enum KittyGraphics {

    /// Build the Kitty graphics protocol byte sequence that transmits and
    /// displays a PNG image inline. `cols`/`rows`, when > 0, scale the image
    /// to a terminal cell grid (Kitty `c=`/`r=`).
    static func sequence(png: Data, cols: Int?, rows: Int?) -> Data {
        let payload = Array(png.base64EncodedString().utf8)

        // First-chunk control data: transmit-and-display (a=T), PNG (f=100),
        // optional cell-grid scaling (c=cols, r=rows).
        var control = "a=T,f=100"
        if let cols = cols, cols > 0 { control += ",c=\(cols)" }
        if let rows = rows, rows > 0 { control += ",r=\(rows)" }

        // The Kitty protocol requires the base64 payload be split into chunks of
        // at most 4096 bytes, each wrapped in an APC (ESC _G ... ESC \) with m=1
        // on every chunk but the last (m=0). Control data goes on the first chunk only.
        let chunkSize = 4096
        var out = Data()
        var offset = 0
        var first = true
        repeat {
            let end = min(offset + chunkSize, payload.count)
            let isLast = end >= payload.count
            let header = first ? "\u{1B}_G\(control),m=\(isLast ? 0 : 1);"
                               : "\u{1B}_Gm=\(isLast ? 0 : 1);"
            out.append(Data(header.utf8))
            out.append(contentsOf: payload[offset..<end])
            out.append(Data("\u{1B}\\".utf8))
            offset = end
            first = false
            if isLast { break }
        } while offset < payload.count
        return out
    }
}
