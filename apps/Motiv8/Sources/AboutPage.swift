import SwiftUI

struct AboutPage: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(short) (\(build)) · core \(coreVersion())"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(alignment: .center, spacing: 20) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 88, height: 88)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("MOTIV8").font(Typeface.head(64)).tracking(-0.5).lineLimit(1).fixedSize()
                    Text("A native control app for the Shure MV7.").font(Typeface.ui(14)).foregroundStyle(Palette.ink2)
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
            .frame(maxWidth: 520, alignment: .leading)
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
