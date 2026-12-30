import Foundation

/// Reads shader code as words, without its comments. Used to see which functions and names a piece of
/// code needs, and to check typed code before it goes to a compiler.
enum ShaderText {
    struct Word {
        let text: String
        /// Where it starts and ends, in UTF-8 bytes.
        let start: Int
        let end: Int
        /// Counted from 1.
        let line: Int
        /// The next character that isn't a space.
        let next: UInt8
        /// The one before it, spaces skipped.
        let previous: UInt8
    }

    private static func isLetter(_ c: UInt8) -> Bool { c == 95 || (65...90).contains(c) || (97...122).contains(c) }
    private static func isDigit(_ c: UInt8) -> Bool { (48...57).contains(c) }
    private static func isSpace(_ c: UInt8) -> Bool { c == 32 || (9...13).contains(c) }

    /// The code with every comment turned into spaces. Lines keep their numbers and bytes their places.
    static func withoutComments(_ code: String) -> [UInt8] {
        var b = Array(code.utf8)
        var i = 0
        while i < b.count {
            guard b[i] == 47, i + 1 < b.count, b[i + 1] == 47 || b[i + 1] == 42 else { i += 1; continue }
            if b[i + 1] == 47 {
                while i < b.count, b[i] != 10 { b[i] = 32; i += 1 }
                continue
            }
            b[i] = 32
            b[i + 1] = 32
            i += 2
            while i < b.count {
                let ends = b[i] == 42 && i + 1 < b.count && b[i + 1] == 47
                if b[i] != 10 { b[i] = 32 }
                i += 1
                if ends { b[i] = 32; i += 1; break }
            }
        }
        return b
    }

    static func words(_ code: String) -> [Word] {
        let b = withoutComments(code)
        var out: [Word] = []
        var i = 0, line = 1
        var previous: UInt8 = 0
        while i < b.count {
            let c = b[i]
            if isLetter(c) {
                let start = i
                while i < b.count, isLetter(b[i]) || isDigit(b[i]) { i += 1 }
                var k = i
                while k < b.count, isSpace(b[k]) { k += 1 }
                out.append(Word(text: String(decoding: b[start..<i], as: UTF8.self), start: start, end: i, line: line,
                                next: k < b.count ? b[k] : 0, previous: previous))
                previous = b[i - 1]
                continue
            }
            if isDigit(c) {
                // A number with its suffix, such as 0.5f, isn't a word.
                while i < b.count, isLetter(b[i]) || isDigit(b[i]) || b[i] == 46 { i += 1 }
                previous = b[i - 1]
                continue
            }
            if c == 10 { line += 1 }
            if !isSpace(c) { previous = c }
            i += 1
        }
        return out
    }

    /// Names followed by a bracket.
    static func calls(in code: String) -> Set<String> {
        Set(words(code).filter { $0.next == 40 }.map(\.text))
    }

    /// Names the code uses by themselves, so not the part after a dot.
    static func names(in code: String) -> Set<String> {
        Set(words(code).filter { $0.previous != 46 }.map(\.text))
    }

    /// The first bracket that has no partner, with its line, or nil when all are closed.
    static func unmatched(_ code: String) -> (bracket: String, line: Int)? {
        let partner: [UInt8: UInt8] = [41: 40, 93: 91, 125: 123]
        var open: [(UInt8, Int)] = []
        var line = 1
        for c in withoutComments(code) {
            if c == 10 { line += 1 }
            if c == 40 || c == 91 || c == 123 { open.append((c, line)) }
            guard let wanted = partner[c] else { continue }
            guard open.last?.0 == wanted else { return (String(UnicodeScalar(c)), line) }
            open.removeLast()
        }
        return open.last.map { (String(UnicodeScalar($0.0)), $0.1) }
    }

    /// What's wrong with typed code before a compiler sees it, and where.
    static func mistake(_ code: String) -> (message: String, line: Int)? {
        if let (bracket, line) = unmatched(code) { return ("This \(bracket) has no partner.", line) }
        let found = words(code)
        if let w = found.first(where: { $0.previous == 35 && $0.text == "include" }) {
            return ("There are no files to include in this app.", w.line)
        }
        if found.isEmpty && !withoutComments(code).contains(where: isDigit) { return ("Type what the node should return.", 1) }
        return nil
    }

    // MARK: Names

    /// Words that can't name an input, because one of the languages or the code around it already uses them.
    static let reserved: Set<String> = Set("""
        asm auto bool break buffer case catch cbuffer char class clip column_major compile const constant constexpr \
        continue default delete device discard do double dword else enum explicit extern false far fixed float for \
        friend goto groupshared half if in include inline inout int interface kernel line lineadj linear long \
        mat matrix mutable namespace near new nointerpolation noperspective nullptr operator out packoffset pass \
        point precise private protected public register return row_major sample sampler samplerstate shared short \
        signed sizeof snorm static string struct switch technique template texture thread threadgroup this throw \
        triangle triangleadj true try typedef typename uint uniform union unorm unsigned using vector vertex fragment \
        virtual void volatile while metal simd vec ray visible \
        abs acos all any asfloat asin asint asuint atan atan2 ceil clamp cos cosh cross ddx ddy degrees determinant \
        distance dot exp exp2 floor fmod frac fwidth isinf isnan length lerp log log10 log2 mad max min mul normalize \
        pow radians rcp reflect refract round rsqrt saturate sign sin sincos sinh smoothstep sqrt step tan tanh \
        transpose trunc mix fract select \
        Paint PixelPaint Parameters View Primitive Material Texture2D Texture3D TextureCube SamplerState \
        Texture2DSample Texture2DSampleLevel Result V In Maps AtPoint FromLayers Out LitSurface MeshOut Vertex \
        Scene SceneView SceneColor SceneDepth SceneNormal ColorNode DepthNode NormalNode \
        ShaderPoint ShaderLayers ShaderMaps ShaderUniforms
        """.split(separator: " ").map(String.init))

    static func isValid(_ name: String) -> Bool {
        guard let first = name.utf8.first, isLetter(first), name.utf8.allSatisfy({ isLetter($0) || isDigit($0) }) else { return false }
        return !reserved.contains(name) && !isVectorName(name) && !name.hasPrefix("gl_") && !name.contains("__")
    }

    static func isType(_ name: String) -> Bool {
        ["float", "half", "int", "uint", "bool", "double", "Texture2D", "SamplerState"].contains(name) || isVectorName(name)
    }

    /// float3, int2x2 and so on.
    private static func isVectorName(_ name: String) -> Bool {
        for type in ["float", "half", "int", "uint", "bool", "double"] where name.hasPrefix(type) {
            let rest = name.dropFirst(type.count)
            if !rest.isEmpty, rest.allSatisfy({ $0.isNumber || $0 == "x" }) { return true }
        }
        return false
    }

    /// What can stay of a name while it's being typed: "2nd rim width!" becomes "ndRimWidth".
    static func letters(_ name: String) -> String {
        var out = ""
        var raise = false
        for u in name.unicodeScalars {
            if u.value < 128, isLetter(UInt8(u.value)) || isDigit(UInt8(u.value)) {
                if out.isEmpty && isDigit(UInt8(u.value)) { continue }
                out += raise ? String(u).uppercased() : String(u)
                raise = false
            } else {
                raise = !out.isEmpty
            }
        }
        while out.contains("__") { out = out.replacingOccurrences(of: "__", with: "_") }
        return out
    }

    /// The closest name both languages accept.
    static func corrected(_ name: String, fallback: String = "Input") -> String {
        let out = letters(name)
        if out.isEmpty || out == "_" { return fallback }
        if isValid(out) { return out }
        let capital = out.prefix(1).uppercased() + out.dropFirst()
        return isValid(capital) ? capital : capital + "1"
    }

    /// The code with one name replaced everywhere, comments left alone.
    static func renaming(_ from: String, to: String, in code: String) -> String {
        var b = Array(code.utf8)
        for w in words(code).reversed() where w.text == from || w.text == from + "Sampler" {
            b.replaceSubrange(w.start..<w.start + from.utf8.count, with: Array(to.utf8))
        }
        return String(decoding: b, as: UTF8.self)
    }

    /// A name in the code for something the app calls "Rim width": RimWidth.
    static func identifier(_ label: String) -> String {
        let words = label.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return corrected(words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(), fallback: "Value")
    }

    /// `name`, or with the first number that makes it new.
    static func unique(_ name: String, in used: inout Set<String>) -> String {
        var out = name
        var n = 2
        while used.contains(out) || !isValid(out) { out = name + "\(n)"; n += 1 }
        used.insert(out)
        return out
    }
}
