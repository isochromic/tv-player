import SwiftUI

/// Settings > About > Open-source licenses. The FFmpeg engine's licenses ask for these notices
/// (texts in Orka/Licenses, bundled as resources) and for links to the exact sources we ship.
struct LicensesView: View {
    /// Keep in step with the AetherEngine version pinned in project.yml.
    static let aetherVersion = "7.82.0"

    private struct Item: Identifiable {
        let name: String
        let detail: String
        let file: String
        let source: String
        var id: String { file }
    }

    private let items: [Item] = [
        Item(name: "AetherEngine \(LicensesView.aetherVersion)",
             detail: "Video engine. LGPL-3.0 with an App Store exception, © Vincent Herbst.",
             file: "AetherEngine",
             source: "https://github.com/superuser404notfound/AetherEngine/tree/\(LicensesView.aetherVersion)"),
        Item(name: "FFmpeg",
             detail: "libavcodec, libavformat, libavutil, libavfilter, libswscale, libswresample. LGPL-2.1-or-later, built without GPL parts, linked dynamically.",
             file: "FFmpeg-LGPL-2.1",
             source: "https://github.com/superuser404notfound/FFmpegBuild/releases"),
        Item(name: "libzvbi", detail: "LGPL-2.0-or-later (under LGPL-2.1); ure.c under MIT.",
             file: "libzvbi-ure", source: "https://github.com/superuser404notfound/FFmpegBuild/releases"),
        Item(name: "dav1d", detail: "AV1 decoder. BSD-2-Clause, © VideoLAN and dav1d authors.",
             file: "dav1d", source: "https://code.videolan.org/videolan/dav1d"),
        Item(name: "zimg", detail: "Image scaling. WTFPL.",
             file: "zimg", source: "https://github.com/sekrit-twc/zimg"),
        Item(name: "libdovi (dovi_tool)", detail: "Dolby Vision metadata. MIT, © quietvoid and contributors.",
             file: "libdovi", source: "https://github.com/quietvoid/dovi_tool"),
        Item(name: "Anime4K", detail: "Line-art upscaling kernels. MIT, © 2019-2021 bloc97.",
             file: "Anime4K", source: "https://github.com/bloc97/Anime4K"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(items) { item in
                    NavigationLink {
                        LicenseTextView(title: item.name, file: item.file)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name).font(.body.weight(.semibold))
                            Text(item.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let url = URL(string: item.source) {
                        Link("Source code", destination: url).font(.caption)
                    }
                }
            } footer: {
                Text("Kroma plays some streams with AetherEngine, which uses FFmpeg. These libraries are dynamically linked frameworks inside the app, so they can be replaced with other builds of the same version.")
            }
        }
        .navigationTitle("Licenses")
        .inlineNavigationTitle()
    }
}

private struct LicenseTextView: View {
    let title: String
    let file: String

    var body: some View {
        ScrollView {
            Text(text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle(title)
        .inlineNavigationTitle()
    }

    private var text: String {
        guard let url = Bundle.main.url(forResource: file, withExtension: "txt"),
              let s = try? String(contentsOf: url, encoding: .utf8) else { return "License text missing." }
        return s
    }
}
