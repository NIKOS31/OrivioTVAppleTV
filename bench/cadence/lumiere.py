"""Benchmark-only: 59 with generated artwork behind every fixture title, so the
backdrop and Lumiere really change. "off" also disables the colour, nothing else.

Both variants load, decode and cross-fade the same pictures. Not a product change.
"""
import pathlib
import sys

tree, variant = pathlib.Path(sys.argv[1]), sys.argv[2]
if variant not in ("on", "off", "snap"):
    raise SystemExit("Unknown variant.")


def edit(path, pairs):
    file = tree / path
    raw = file.read_bytes().decode("utf-8")
    text = raw.replace("\r\n", "\n")
    for old, new in pairs:
        if text.count(old) != 1:
            raise SystemExit("Anchor not found exactly once: " + old.strip()[:70])
        text = text.replace(old, new)
    file.write_bytes((text.replace("\n", "\r\n") if "\r\n" in raw else text).encode("utf-8"))


edit("OrivioTV/Screens/HomeView.swift", [(
    'background: column < 2 ? "ntv-fixture://background/\\(column)" : nil,',
    'background: "https://bench.invalid/home/\\(row)/\\(column).jpg",')])
edit("OrivioTV/Custom/Screens/NTVCatalogView.swift", [(
    'name: "Titre de catalogue \\(index + 1)", releaseInfo: "2025")',
    'name: "Titre de catalogue \\(index + 1)",\n'
    '                              background: "https://bench.invalid/\\(source.catalog.id)/\\(index).jpg", releaseInfo: "2025")')])
edit("OrivioTV/Components/Components.swift", [(
    "        let key = memoryKey(value)\n        if key == shownKey {\n",
    '        if value.hasPrefix("https://bench.invalid/") {\n'
    "            guard memoryKey(value) != shownKey else { return }\n"
    "            let art = await NTVBenchArt.image(value)\n"
    "            if Task.isCancelled { return }\n"
    "            show(art, key: memoryKey(value), duration: 0.28)\n"
    "            await onImage?(art)\n"
    "            return\n"
    "        }\n"
    "        let key = memoryKey(value)\n        if key == shownKey {\n")])
if variant == "off":
    edit("OrivioTV/Custom/DesignSystem/NTVViewport.swift", [(
        "let tint = performance.settings.lumiere ? store.value : nil",
        "let tint: NTVArtworkTint? = nil // bench 59n: colour off")])

if variant == "snap":
    edit("OrivioTV/Custom/DesignSystem/NTVViewport.swift", [(
        "            .animation(performance.artworkFadeInEffective\n"
        "                       ? performance.motion(.easeOut(duration: 0.35)) : nil, value: tint)\n",
        "            .animation(nil, value: tint) // bench 59s: colour changes at once\n")])

probe = tree / "OrivioTV/Components/NTVCadenceProbe.swift"
probe.write_bytes(probe.read_bytes() + b'''
/// Benchmark-only: one 1920x1080 picture per URL, a strong hue and some detail.
enum NTVBenchArt {
    nonisolated(unsafe) private static let cache = NSCache<NSString, UIImage>()
    static func image(_ url: String) async -> UIImage {
        if let known = cache.object(forKey: url as NSString) { return known }
        let made = await Task.detached(priority: .utility) { draw(url) }.value
        cache.setObject(made, forKey: url as NSString)
        return made
    }
    private static func draw(_ url: String) -> UIImage {
        let seed = url.utf8.reduce(7) { ($0 &* 31 &+ Int($1)) & 0xffff }
        let hue = CGFloat(seed % 360) / 360
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 1920, height: 1080), format: format).image { context in
            UIColor(hue: hue, saturation: 0.75, brightness: 0.45, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
            for i in 0..<60 {
                let x = CGFloat((seed &* 13 &+ i &* 317) % 1920), y = CGFloat((seed &* 7 &+ i &* 211) % 1080)
                UIColor(hue: hue, saturation: 0.6, brightness: 0.2 + CGFloat(i % 8) * 0.09, alpha: 0.7).setFill()
                context.cgContext.fillEllipse(in: CGRect(x: x, y: y, width: 260, height: 180))
            }
        }
    }
}
''')
print("Lumiere", variant)
