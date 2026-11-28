import SwiftUI

struct AboutPage: View {
    private static let titleSize: CGFloat = 80
    /// Big Shoulders' cap height, measured from a render: about 0.79 of its point size.
    private static let capHeight: CGFloat = (titleSize * 0.79).rounded()
    /// Width of the credit labels, so every value starts on one line.
    private static let labelWidth: CGFloat = 96

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(short) (\(build)) · core \(coreVersion())"
    }

    var body: some View {
        // One column, as wide as its widest line; the rules span exactly that.
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                // Lockup: the tile sits on the wordmark's baseline and rises to its cap height.
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    M8Mark(size: Self.capHeight)
                        .overlay(RoundedRectangle(cornerRadius: Self.capHeight * 0.23).strokeBorder(Palette.seam))
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] }
                        .accessibilityHidden(true)
                    Text("MOTIV8").font(Typeface.head(Self.titleSize)).tracking(-0.5).lineLimit(1).fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("A native control app for the Shure MV7.").font(Typeface.ui(15)).foregroundStyle(Palette.ink2)
                    Text(version).font(Typeface.ui(12)).foregroundStyle(Palette.ink3).textSelection(.enabled)
                }
            }

            VStack(alignment: .leading, spacing: 16) {
                rule
                credit("Made by") {
                    Text("Sachin Bhatnagar").font(Typeface.ui(13, .semibold)).foregroundStyle(Palette.ink)
                    Text("Studio 8 Collective · India").font(Typeface.ui(13)).foregroundStyle(Palette.ink2)
                    link("stacksauce.dev", "https://stacksauce.dev")
                }
                credit("Source") {
                    Text("Open source under the MIT licence").font(Typeface.ui(13)).foregroundStyle(Palette.ink2)
                    link("github.com/sachinbhatnagar/motiv8", "https://github.com/sachinbhatnagar/motiv8")
                }
                credit("Typefaces") {
                    Text("Big Shoulders and Archivo, SIL Open Font Licence").font(Typeface.ui(13)).foregroundStyle(Palette.ink2)
                }
                rule
            }

            Text("Not affiliated with Shure Inc. Shure and MV7 are trademarks of Shure Inc.")
                .font(Typeface.ui(11)).foregroundStyle(Palette.ink3)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 40).padding(.vertical, 32)
    }

    private var rule: some View {
        Rectangle().fill(Palette.seam).frame(height: 1).frame(maxWidth: .infinity)
    }

    private func credit<C: View>(_ label: String, @ViewBuilder _ value: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(label).font(Typeface.ui(12)).foregroundStyle(Palette.ink3)
                .frame(width: Self.labelWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) { value() }
        }
        .accessibilityElement(children: .combine)
    }

    private func link(_ title: String, _ url: String) -> some View {
        Link(destination: URL(string: url)!) {
            HStack(spacing: 4) {
                Text(title).font(Typeface.ui(13, .semibold))
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(Palette.link)
        }
        .padding(.top, 3)
        .help("Open \(url)")
    }
}
