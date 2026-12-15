import SwiftUI
import OrkaCore
#if os(iOS)
import AVFoundation
#endif

/// Settings › Send to TV: sends saved playlists (and their logins) to Kroma on an Android TV,
/// Google TV or Fire TV box over the home network. On the TV: Settings › Import from phone shows a
/// QR code; the iPhone scans it (or the Camera app opens it in Kroma). The Mac, or an iPhone
/// without camera access, types the address and code shown under the QR code instead.
struct SendToTVView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var target: TVTransfer.Target?
    @State private var typing = false
    @State private var address = ""
    @State private var code = ""
    @State private var selected: Set<String> = []
    @State private var state: SendState = .idle
    @State private var cameraAllowed: Bool?
    @State private var sendFavorites = true
    @State private var sendGroups = true
    @State private var sendTeams = true
    @State private var sendSettings = true

    enum SendState: Equatable {
        case idle, sending, sent(String), failed(String)
    }

    init(target: TVTransfer.Target? = nil) {
        _target = State(initialValue: target)
    }

    private static var canScan: Bool {
        #if os(iOS)
        AVCaptureDevice.default(for: .video) != nil
        #else
        false
        #endif
    }

    private static var deviceName: String {
        #if os(macOS)
        "Mac"
        #else
        "iPhone"
        #endif
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.tvPlaylists.isEmpty {
                    ContentUnavailableView("No playlists yet", systemImage: "tv",
                                           description: Text("Add a playlist first, then send it to your TV."))
                } else if target == nil && !typing && Self.canScan && cameraAllowed != false {
                    scanner
                } else {
                    form
                }
            }
            .background(OrkaBackground())
            .navigationTitle("Send to TV")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isSent ? "Done" : "Cancel") { dismiss() }
                }
            }
        }
        .onAppear {
            if selected.isEmpty { selected = Set(model.tvPlaylists.map(\.id)) }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 520)
        #endif
    }

    private var isSent: Bool {
        if case .sent = state { return true }
        return false
    }

    // MARK: Scanning (iPhone)

    @ViewBuilder
    private var scanner: some View {
        #if os(iOS)
        ZStack {
            Color.black.ignoresSafeArea()
            if cameraAllowed == true {
                QRScannerView { text in
                    if let t = TVTransfer.target(link: text) { target = t }
                }
                .ignoresSafeArea()
            }
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(.white.opacity(0.85), lineWidth: 3)
                .frame(width: 250, height: 250)
            VStack {
                Spacer()
                VStack(spacing: 12) {
                    Text("Point at the QR code on your TV")
                        .font(.headline)
                    Text("On the TV, open Kroma › Settings › Import from phone.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Type the code instead") { typing = true }
                        .buttonStyle(.glass)
                }
                .padding(20)
                .frame(maxWidth: .infinity)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .padding(16)
            }
        }
        .task {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: cameraAllowed = true
            case .notDetermined: cameraAllowed = await AVCaptureDevice.requestAccess(for: .video)
            default: cameraAllowed = false
            }
        }
        #else
        form
        #endif
    }

    // MARK: Choosing and sending

    private var form: some View {
        List {
            Section {
                if let target {
                    LabeledContent("TV", value: target.host)
                    if Self.canScan {
                        Button("Scan a different code") {
                            self.target = nil
                            typing = false
                            state = .idle
                        }
                    }
                } else {
                    TextField("Address, like 192.168.0.216:47823", text: $address)
                        .plainTextEntry(.url)
                    TextField("Code, like ABCDE-FGHJK", text: $code)
                        .plainTextEntry()
                    if Self.canScan && cameraAllowed != false {
                        Button("Scan the QR code instead") { typing = false }
                    }
                }
            } header: {
                Text("Your TV")
            } footer: {
                if target == nil {
                    Text(cameraAllowed == false
                         ? "Camera access is off for Kroma (you can turn it on in the Settings app). On the TV, Kroma › Settings › Import from phone shows the address and code."
                         : "On the TV, Kroma › Settings › Import from phone shows the address and code under the QR code.")
                }
            }

            Section {
                ForEach(model.tvPlaylists) { p in
                    Button {
                        if selected.contains(p.id) { selected.remove(p.id) } else { selected.insert(p.id) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).foregroundStyle(.primary)
                                Text(p.isJellyfin ? "Jellyfin · \(p.username)" : p.isM3U ? "M3U link" : "Xtream login · \(p.username)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: selected.contains(p.id) ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(selected.contains(p.id) ? model.accent : .secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Playlists to send")
            } footer: {
                Text(model.tvPlaylists.contains(where: \.isJellyfin)
                     ? "They go straight to the TV over your Wi‑Fi, encrypted with the TV's code. A Jellyfin server signs the TV in with its own login through Quick Connect (turn it on in Jellyfin's Dashboard if it's off); your password isn't needed."
                     : "They go straight to the TV over your Wi‑Fi, encrypted with the TV's code. Nothing goes through the internet.")
            }

            Section {
                Toggle(isOn: $sendFavorites) {
                    labeled("Favorite channels", model.favorites.isEmpty ? "None yet" : "\(model.favorites.count) saved")
                }
                Toggle(isOn: $sendGroups) {
                    labeled("Channel groups", "Which groups are shown or hidden, and Home's Live TV groups")
                }
                Toggle(isOn: $sendTeams) {
                    labeled("My teams", model.favoriteTeams.isEmpty ? "None yet" : "\(model.favoriteTeams.count) selected")
                }
                Toggle(isOn: $sendSettings) {
                    labeled("Scores and accent color", "\(model.showScores ? "Scores shown" : "Scores hidden") · \(model.accentName)")
                }
            } header: {
                Text("Also send")
            } footer: {
                Text("Favorites and teams are added to the TV's own. Channel groups and settings are set to match this \(Self.deviceName).")
            }
            .tint(model.accent)

            Section {
                Button(action: send) {
                    HStack {
                        Spacer()
                        if state == .sending {
                            ProgressView()
                        } else {
                            Text(selected.count == 1 ? "Send 1 playlist" : "Send \(selected.count) playlists").bold()
                        }
                        Spacer()
                    }
                }
                .disabled(selected.isEmpty || state == .sending || (target == nil && TVTransfer.target(address: address, code: code) == nil))
                switch state {
                case .sent(let message):
                    Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(model.accent)
                case .failed(let message):
                    Text(message).foregroundStyle(.red)
                default:
                    EmptyView()
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func labeled(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    /// Favorites, groups, teams and settings for the chosen playlists, as the toggles say.
    private func extras(for chosen: [Playlist]) -> TVTransfer.Extras {
        var e = TVTransfer.Extras()
        let store = Store()
        for p in chosen {
            if sendFavorites {
                let ids = model.favorites.filter { $0.playlistId == p.id }.map(\.streamId)
                if !ids.isEmpty { e.favorites[p.id] = ids }
            }
            if sendGroups {
                e.hiddenGroups[p.id] = store.load("hidden_groups_\(p.id)", as: [String].self)
                e.featuredGroups[p.id] = store.load("featured_groups_\(p.id)", as: [String].self)
            }
        }
        if sendTeams && !model.favoriteTeams.isEmpty { e.teams = model.favoriteTeams.sorted() }
        if sendSettings {
            e.showScores = model.showScores
            e.accent = model.accentName
        }
        return e
    }

    private func send() {
        guard let t = target ?? TVTransfer.target(address: address, code: code) else {
            state = .failed("Check the address and code against the TV screen.")
            return
        }
        let chosen = model.tvPlaylists.filter { selected.contains($0.id) }
        state = .sending
        Task {
            do {
                let r = try await TVTransfer.send(chosen, to: t, from: Self.deviceName, extras: extras(for: chosen))
                let what = r.summary
                var text = what.isEmpty ? "Sent. The TV already had everything." : "Sent. The TV got " + what + "."
                if !r.problems.isEmpty { text += "\n" + r.problems.joined(separator: "\n") }
                state = .sent(text)
            } catch {
                var message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if let e = error as? TVTransfer.TransferError, case .unreachable = e {
                    message += " If Kroma asked to find devices on your network, allow it and tap Send again."
                }
                state = .failed(message)
            }
        }
    }
}

#if os(iOS)
/// Camera preview that reports QR codes it sees.
struct QRScannerView: UIViewRepresentable {
    var onCode: (String) -> Void

    func makeUIView(context: Context) -> QRScannerPreview {
        let view = QRScannerPreview()
        view.onCode = onCode
        view.start()
        return view
    }

    func updateUIView(_ view: QRScannerPreview, context: Context) {
        view.onCode = onCode
    }

    static func dismantleUIView(_ view: QRScannerPreview, coordinator: ()) {
        view.stop()
    }
}

final class QRScannerPreview: UIView, AVCaptureMetadataOutputObjectsDelegate {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    private var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    private let session = AVCaptureSession()
    var onCode: ((String) -> Void)?
    private var last: String?

    func start() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        previewLayer.session = session
        previewLayer.videoGravity = .resizeAspectFill
        let s = session
        DispatchQueue.global(qos: .userInitiated).async { s.startRunning() }
    }

    func stop() {
        let s = session
        DispatchQueue.global(qos: .userInitiated).async { s.stopRunning() }
    }

    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                                    from connection: AVCaptureConnection) {
        guard let text = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, text != self.last else { return }
            self.last = text
            self.onCode?(text)
        }
    }
}
#endif
