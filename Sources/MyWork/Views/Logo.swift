import AppKit
import SwiftUI

/// MyWork logo mark: gradient calendar with checklist card, check mark and orbit swoosh.
struct LogoMark: View {
    var size: CGFloat = 64
    static let cyan = Color(red: 0.0, green: 0.68, blue: 0.95)
    static let blue = Color(red: 0.07, green: 0.42, blue: 0.93)
    static let indigo = Color(red: 0.20, green: 0.25, blue: 0.80)
    static let purple = Color(red: 0.52, green: 0.22, blue: 0.85)
    static let navy = Color(red: 0.06, green: 0.12, blue: 0.27)

    var body: some View {
        let s = size
        ZStack {
            // Calendar body
            RoundedRectangle(cornerRadius: s * 0.13, style: .continuous)
                .fill(LinearGradient(colors: [Self.blue, Self.indigo, Self.purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: s * 0.62, height: s * 0.60)
                .offset(x: s * 0.04, y: s * 0.03)
            // Binder rings
            ForEach([-0.06, 0.16], id: \.self) { x in
                Capsule().fill(Self.navy).frame(width: s * 0.045, height: s * 0.12)
                    .overlay(Capsule().stroke(Color.white, lineWidth: s * 0.012))
                    .offset(x: s * x, y: -s * 0.27)
            }
            // White card with checklist
            RoundedRectangle(cornerRadius: s * 0.04, style: .continuous).fill(Color.white)
                .frame(width: s * 0.48, height: s * 0.36).offset(x: s * 0.02, y: s * 0.06)
            VStack(alignment: .leading, spacing: s * 0.045) {
                Capsule().fill(Self.blue).frame(width: s * 0.17, height: s * 0.022)
                ForEach(0..<2, id: \.self) { _ in
                    HStack(spacing: s * 0.03) {
                        Circle().fill(Self.blue).frame(width: s * 0.035)
                        Capsule().fill(Self.cyan.opacity(0.85)).frame(width: s * 0.13, height: s * 0.022)
                    }
                }
            }.offset(x: -s * 0.05, y: s * 0.07)
            CheckShape().stroke(Self.indigo, style: StrokeStyle(lineWidth: s * 0.04, lineCap: .round, lineJoin: .round))
                .frame(width: s * 0.13, height: s * 0.09).offset(x: s * 0.15, y: -s * 0.0)
            // Orbit swoosh
            Ellipse()
                .trim(from: 0.04, to: 0.62)
                .stroke(LinearGradient(colors: [Self.cyan, Self.blue, Self.purple], startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: s * 0.06, lineCap: .round))
                .frame(width: s * 0.86, height: s * 0.30)
                .rotationEffect(.degrees(-20))
                .offset(x: 0, y: s * 0.16)
        }
        .frame(width: s, height: s)
    }
}

struct CheckShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.midY))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.35, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        return p
    }
}

/// "MyWork" wordmark with the gradient "Work" and tagline.
struct LogoWordmark: View {
    var size: CGFloat = 22
    var tagline = true
    @Environment(\.colorScheme) var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: size * 0.12) {
            HStack(spacing: 0) {
                Text("My").foregroundStyle(scheme == .dark ? Color.white : LogoMark.navy)
                Text("Work").foregroundStyle(LinearGradient(colors: [LogoMark.cyan, LogoMark.blue, LogoMark.purple], startPoint: .leading, endPoint: .trailing))
            }.font(.system(size: size, weight: .heavy, design: .rounded))
            if tagline {
                Text("PLAN · TRACK · FOCUS · ACHIEVE").font(.system(size: size * 0.32, weight: .semibold)).kerning(size * 0.06).foregroundStyle(.secondary)
            }
        }
    }
}

struct LogoLockup: View {
    var size: CGFloat = 40
    var body: some View {
        HStack(spacing: size * 0.25) { LogoMark(size: size); LogoWordmark(size: size * 0.5) }
    }
}

/// App icon artwork (rendered to PNG by `MyWork --render-icon <path>` during install).
struct AppIconArt: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 190, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.97, green: 0.97, blue: 1.0), Color(red: 0.88, green: 0.91, blue: 0.99)], startPoint: .top, endPoint: .bottom))
                .frame(width: 864, height: 864)
                .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
            LogoMark(size: 760)
        }.frame(width: 1024, height: 1024)
    }
}

enum IconRenderer {
    @MainActor static func render(to path: String) -> Int32 {
        let r = ImageRenderer(content: AppIconArt())
        r.scale = 1
        guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return 1 }
        do { try png.write(to: URL(fileURLWithPath: path)); return 0 } catch { return 1 }
    }
}
