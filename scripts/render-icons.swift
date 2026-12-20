// Desenha os gráficos da app sem dependências (só AppKit):
//   icons/app-icon.png            1024×1024, o ícone da app
//   icons/dmg-background.png      920×420, fundo da janela do DMG (seta app → Aplicações)
//   icons/dmg-background@2x.png   1840×840, o mesmo para ecrãs retina
// Uso: swift scripts/render-icons.swift   (a partir da raiz do repo)
// As posições dos ícones no DMG (280,190 e 640,190) estão em scripts/dmg-layout.sh.
// 920 px de largura: o Finder recente não deixa a janela ficar mais estreita do que isso.
import AppKit

let dir = URL(fileURLWithPath: "icons", isDirectory: true)
try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

func render(_ w: Int, _ h: Int, _ name: String, _ draw: (CGRect) -> Void) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(CGRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name))
    print("gravado: icons/\(name)")
}

func symbol(_ name: String, pointSize: CGFloat, color: NSColor) -> NSImage {
    let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        .applying(.init(paletteColors: [color]))
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(cfg)!
}

// Ícone: quadrado arredondado com gradiente do HDR (âmbar → magenta → azul profundo),
// um sol a brilhar e a etiqueta «10-bit».
render(1024, 1024, "app-icon.png") { r in
    let inset = r.insetBy(dx: 100, dy: 100)
    let shape = NSBezierPath(roundedRect: inset, xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.shadowBlurRadius = 28
    shadow.set()
    NSColor.black.setFill(); shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    shape.addClip()
    NSGradient(colors: [NSColor(srgbRed: 0.07, green: 0.08, blue: 0.22, alpha: 1),
                        NSColor(srgbRed: 0.55, green: 0.12, blue: 0.45, alpha: 1),
                        NSColor(srgbRed: 1.00, green: 0.62, blue: 0.18, alpha: 1)])!
        .draw(in: inset, angle: 70)
    // Brilho por trás do sol.
    NSGradient(colors: [NSColor(white: 1, alpha: 0.55), NSColor(white: 1, alpha: 0)])!
        .draw(fromCenter: CGPoint(x: 512, y: 560), radius: 0, toCenter: CGPoint(x: 512, y: 560), radius: 330, options: [])

    let sun = symbol("sun.max.fill", pointSize: 360, color: .white)
    let s = sun.size
    sun.draw(in: CGRect(x: 512 - s.width / 2, y: 560 - s.height / 2, width: s.width, height: s.height))

    let label = "10-bit" as NSString
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 120, weight: .heavy),
        .foregroundColor: NSColor.white.withAlphaComponent(0.92),
    ]
    let ls = label.size(withAttributes: attrs)
    label.draw(at: CGPoint(x: 512 - ls.width / 2, y: 175), withAttributes: attrs)
}

// Fundo do DMG: claro, com uma seta entre os dois ícones e uma linha de instruções.
for (scale, name) in [(1, "dmg-background.png"), (2, "dmg-background@2x.png")] {
    render(920 * scale, 420 * scale, name) { r in
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        NSGradient(colors: [NSColor(srgbRed: 0.98, green: 0.97, blue: 0.95, alpha: 1),
                            NSColor(srgbRed: 0.93, green: 0.91, blue: 0.95, alpha: 1)])!
            .draw(in: CGRect(x: 0, y: 0, width: 920, height: 420), angle: -90)
        // Coordenadas do Finder têm y para baixo; aqui y sobe: y = 420 - 190.
        let cy: CGFloat = 420 - 190
        let ink = NSColor(srgbRed: 0.55, green: 0.12, blue: 0.45, alpha: 1)
        ink.setStroke(); ink.setFill()
        let shaft = NSBezierPath()
        shaft.move(to: CGPoint(x: 376, y: cy)); shaft.line(to: CGPoint(x: 508, y: cy))
        shaft.lineWidth = 10; shaft.lineCapStyle = .round; shaft.stroke()
        let head = NSBezierPath()
        head.move(to: CGPoint(x: 544, y: cy))
        head.line(to: CGPoint(x: 500, y: cy + 26)); head.line(to: CGPoint(x: 500, y: cy - 26)); head.close()
        head.fill()

        let text = "Drag HDR Lock to Applications" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: NSColor(white: 0.35, alpha: 1),
        ]
        let ts = text.size(withAttributes: attrs)
        text.draw(at: CGPoint(x: 460 - ts.width / 2, y: 70), withAttributes: attrs)
    }
}
