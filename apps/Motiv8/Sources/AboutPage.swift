import SwiftUI

struct AboutPage: View {
    private static let titleSize: CGFloat = 80
    /// Big Shoulders' cap height, measured from a render: about 0.79 of its point size.
    private static let capHeight: CGFloat = (titleSize * 0.79).rounded()

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(short) (\(build)) · core \(coreVersion())"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 10) {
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

            VStack(alignment: .leading, spacing: 4) {
                Text("Developed by Sachin Bhatnagar").font(Typeface.ui(15, .semibold))
                Text("Studio 8 Collective | India").font(Typeface.ui(13)).foregroundStyle(Palette.ink2)
                Link(destination: URL(string: "https://stacksauce.dev")!) {
                    HStack(spacing: 4) {
                        Text("stacksauce.dev").font(Typeface.ui(13, .semibold))
                        Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Palette.link)
                }
                .padding(.top, 6)
            }
            .padding(.vertical, 16).padding(.horizontal, 18)
            .frame(maxWidth: 560, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.seam))

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Open source under the MIT licence").font(Typeface.ui(12)).foregroundStyle(Palette.ink2)
                    Text("·").foregroundStyle(Palette.ink3)
                    Link("Source on GitHub", destination: URL(string: "https://github.com/sachinbhatnagar/motiv8")!)
                        .font(Typeface.ui(12, .semibold)).foregroundStyle(Palette.link)
                }
                Text("Not affiliated with Shure Inc. Shure and MV7 are trademarks of Shure Inc.")
                    .font(Typeface.ui(12)).foregroundStyle(Palette.ink3)
                Text("Typefaces: Big Shoulders and Archivo, under the SIL Open Font Licence.")
                    .font(Typeface.ui(12)).foregroundStyle(Palette.ink3)
            }
        }
        .padding(.horizontal, 40).padding(.vertical, 32)
    }
}
