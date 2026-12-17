import Foundation
import Metal

/// Parses standard Adobe / Premiere Pro Lumetri `.cube` 3D LUT files into an Apple Metal 3D Texture.
final class CubeLUTLoader {
    struct LoadedLUT {
        let texture: MTLTexture
        let size: Int
        let title: String
    }

    static func makeIdentityLUT(device: MTLDevice) -> LoadedLUT {
        let size = 2
        var rgba: [Float] = []
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    rgba.append(Float(r))
                    rgba.append(Float(g))
                    rgba.append(Float(b))
                    rgba.append(1.0)
                }
            }
        }
        let tex = makeTexture3D(device: device, size: size, rgba: rgba)!
        return LoadedLUT(texture: tex, size: size, title: "Identity")
    }

    static func load(url: URL, device: MTLDevice) throws -> LoadedLUT {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let content = try String(contentsOf: url, encoding: .utf8)
        var size = 0
        var title = url.deletingPathExtension().lastPathComponent
        var rgba: [Float] = []

        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard let first = parts.first else { continue }
            let key = first.uppercased()
            if key == "LUT_3D_SIZE", parts.count >= 2, let n = Int(parts[1]), n >= 2, n <= 129 {
                size = n
                rgba.reserveCapacity(n * n * n * 4)
                continue
            }
            if key == "TITLE", parts.count >= 2 {
                title = line.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " \""))
                continue
            }
            if key == "DOMAIN_MIN" || key == "DOMAIN_MAX" || key == "LUT_1D_SIZE" {
                continue
            }
            if parts.count >= 3,
               let r = Float(parts[0]),
               let g = Float(parts[1]),
               let b = Float(parts[2]) {
                rgba.append(r)
                rgba.append(g)
                rgba.append(b)
                rgba.append(1.0)
            }
        }

        guard size >= 2, rgba.count == size * size * size * 4,
              let tex = makeTexture3D(device: device, size: size, rgba: rgba) else {
            throw NSError(domain: "CubeLUTLoader", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid .cube 3D LUT (size=\(size), entries=\(rgba.count / 4))"])
        }
        return LoadedLUT(texture: tex, size: size, title: title)
    }

    private static func makeTexture3D(device: MTLDevice, size: Int, rgba: [Float]) -> MTLTexture? {
        // Apple iOS GPUs require .rgba16Float (NOT .rgba32Float) for hardware trilinear filter::linear!
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba16Float
        desc.width = size
        desc.height = size
        desc.depth = size
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }

        var rgba16 = [UInt16](repeating: 0, count: rgba.count)
        for i in 0..<rgba.count {
            rgba16[i] = Float16(rgba[i]).bitPattern
        }

        let bytesPerRow = size * 4 * MemoryLayout<UInt16>.stride
        let bytesPerImage = bytesPerRow * size
        rgba16.withUnsafeBytes { ptr in
            tex.replace(
                region: MTLRegionMake3D(0, 0, 0, size, size, size),
                mipmapLevel: 0,
                slice: 0,
                withBytes: ptr.baseAddress!,
                bytesPerRow: bytesPerRow,
                bytesPerImage: bytesPerImage
            )
        }
        return tex
    }
}
