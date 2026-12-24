import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var appState: MobileCoreAppState
    @State private var isImporterPresented = false
    @State private var modelPendingDeletion: ModelMetadata?

    private let actionColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    private var ggufTypes: [UTType] {
        [UTType(filenameExtension: "gguf") ?? .data]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    hero
                    capabilitiesBar
                    metricStrip
                    controlsSection
                    if appState.canCancelChat || !appState.lastReply.isEmpty {
                        replySection
                    }
                    modelsSection
                    inferenceSection
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("TuiMa")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Palette.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        appState.refreshModels()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(appState.isBusy)
                    .accessibilityLabel("Refresh")
                }
            }
            .fileImporter(
                isPresented: $isImporterPresented,
                allowedContentTypes: ggufTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        appState.importModel(from: url)
                    }
                case .failure(let error):
                    appState.statusMessage = error.localizedDescription
                }
            }
            .confirmationDialog(
                "Delete Model?",
                isPresented: Binding(
                    get: { modelPendingDeletion != nil },
                    set: { if !$0 { modelPendingDeletion = nil } }
                ),
                titleVisibility: .visible,
                presenting: modelPendingDeletion
            ) { model in
                Button("Delete \(model.sizeLabel)", role: .destructive) {
                    appState.deleteModel(model)
                    modelPendingDeletion = nil
                }
                Button("Cancel", role: .cancel) {
                    modelPendingDeletion = nil
                }
            } message: { model in
                Text("Remove \(model.fileName) and reclaim \(model.sizeLabel)? This cannot be undone.")
            }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 0) {
                        Text("Tui")
                            .foregroundStyle(Palette.ink)
                        Text("Ma")
                            .foregroundStyle(Palette.blue)
                    }
                    .font(.system(size: 28, weight: .black, design: .rounded))

                    Text("MobileCore v2")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 5) {
                    StatusPill(
                        title: appState.isServerRunning ? "API online" : "API offline",
                        systemImage: appState.isServerRunning ? "bolt.horizontal.circle.fill" : "bolt.horizontal.circle",
                        tint: appState.isServerRunning ? Palette.mintDark : Palette.muted
                    )
                    StatusPill(
                        title: appState.acceleratorLabel,
                        systemImage: appState.backendInfo.accelerator == "metal" ? "sparkles" : "cpu",
                        tint: appState.backendInfo.accelerator == "metal" ? Palette.blue : Palette.ink
                    )
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(activeModelTitle)
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Text(appState.isServerRunning ? "http://127.0.0.1:8080/v1" : appState.statusMessage)
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if appState.operation.isActive {
                OperationBanner(
                    operation: appState.operation,
                    isCancelling: appState.isChatCancelling,
                    onCancel: appState.canCancelChat ? { appState.cancelTestChat() } : nil
                )
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Palette.stroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var capabilitiesBar: some View {
        WrappingChipLayout(spacing: 6, lineSpacing: 6) {
            CapabilityBadge(title: "SSE", emphasized: true)
            CapabilityBadge(title: "Tools", emphasized: true)
            CapabilityBadge(title: "JSON", emphasized: true)
            CapabilityBadge(title: "Embed", emphasized: true)
            if appState.backendInfo.metalAvailable {
                CapabilityBadge(title: "Metal", emphasized: true)
            }
            if appState.backendInfo.accelerateAvailable {
                CapabilityBadge(title: "Accelerate", emphasized: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metricStrip: some View {
        LazyVGrid(columns: actionColumns, spacing: 8) {
            MetricCard(
                title: "Library",
                value: "\(appState.models.count) GGUF",
                caption: appState.models.isEmpty ? "Tap Import" : "ready local",
                systemImage: "shippingbox",
                tint: Palette.blue
            )
            MetricCard(
                title: "Decode",
                value: speedLabel,
                caption: "local speed",
                systemImage: "speedometer",
                tint: Palette.mintDark
            )
            MetricCard(
                title: "Memory",
                value: memoryLabel,
                caption: appState.acceleratorLabel,
                systemImage: "memorychip",
                tint: Palette.ink
            )
            MetricCard(
                title: "Endpoint",
                value: appState.isServerRunning ? "Online" : "Offline",
                caption: "127.0.0.1:8080",
                systemImage: "network",
                tint: appState.isServerRunning ? Palette.mintDark : Palette.muted
            )
        }
    }

    private var controlsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Controls", subtitle: "Local runtime", systemImage: "slider.horizontal.3")

            Button {
                if appState.activeModel == "none" {
                    appState.loadDefaultModel()
                } else {
                    appState.unloadModel()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: appState.activeModel == "none" ? "play.fill" : "eject.fill")
                        .font(.subheadline.weight(.bold))
                    Text(appState.activeModel == "none" ? "Load Default Model" : "Unload \(appState.activeModel)")
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(Palette.primaryButtonForeground)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(appState.activeModel == "none" ? Palette.blue : Palette.ink)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(appState.isBusy || (appState.activeModel == "none" && appState.models.isEmpty))
            .opacity((appState.isBusy || (appState.activeModel == "none" && appState.models.isEmpty)) ? 0.52 : 1)

            LazyVGrid(columns: actionColumns, spacing: 8) {
                ControlTile(
                    title: "Import GGUF",
                    subtitle: "Choose file",
                    systemImage: "square.and.arrow.down",
                    tint: Palette.blue,
                    isDisabled: appState.isBusy
                ) {
                    isImporterPresented = true
                }

                ControlTile(
                    title: appState.isServerRunning ? "Stop API" : "Start API",
                    subtitle: "127.0.0.1:8080",
                    systemImage: appState.isServerRunning ? "stop.fill" : "network",
                    tint: appState.isServerRunning ? Palette.ink : Palette.mintDark,
                    isDisabled: appState.isBusy
                ) {
                    appState.isServerRunning ? appState.stopServer() : appState.startServer()
                }

                ControlTile(
                    title: appState.copiedToastVisible ? "Copied!" : "Copy API Config",
                    subtitle: "v2 URL + curl",
                    systemImage: appState.copiedToastVisible ? "checkmark.circle.fill" : "doc.on.doc",
                    tint: appState.copiedToastVisible ? Palette.mintDark : Palette.ink,
                    isDisabled: false
                ) {
                    appState.copyAPIConfig()
                }

                ControlTile(
                    title: "Test Chat",
                    subtitle: appState.activeModel == "none" ? "Load first" : "64 tokens stream",
                    systemImage: "message.badge.waveform",
                    tint: Palette.mintDark,
                    isDisabled: appState.isBusy || appState.activeModel == "none"
                ) {
                    appState.runTestChat()
                }
            }
        }
        .sectionSurface()
    }

    private var modelsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Models", subtitle: "GGUF library", systemImage: "cube.box")
            if appState.models.isEmpty {
                EmptyState(
                    title: "No local model",
                    subtitle: "Import or push a GGUF file into the app model library.",
                    systemImage: "doc.badge.plus"
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(appState.models) { model in
                        ModelRow(
                            model: model,
                            isBusy: appState.isBusy,
                            onLoad: { appState.loadModel(model) },
                            onSetDefault: { appState.setDefaultModel(model) },
                            onDelete: { modelPendingDeletion = model }
                        )
                        if model.id != appState.models.last?.id {
                            Divider()
                                .padding(.leading, 52)
                        }
                    }
                }
            }
        }
        .sectionSurface()
    }

    private var inferenceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Inference", subtitle: "Last run", systemImage: "waveform.path.ecg")
            LazyVGrid(columns: actionColumns, spacing: 10) {
                StatTile(title: "Tok/s", value: String(format: "%.2f", appState.lastMetrics.decodeTokensPerSecond))
                StatTile(title: "TTFT", value: "\(appState.lastMetrics.firstTokenMs) ms")
                StatTile(title: "Decode", value: "\(appState.lastMetrics.decodeMs) ms")
                StatTile(title: "Total", value: "\(appState.lastMetrics.totalMs) ms")
            }
        }
        .sectionSurface()
    }

    private var replySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(
                title: "Reply",
                subtitle: appState.canCancelChat ? "Streaming output" : "Generated text",
                systemImage: "text.bubble"
            )
            Text(replyText)
                .font(.body)
                .foregroundStyle(Palette.ink)
                .lineSpacing(3)
                .textSelection(.enabled)
        }
        .sectionSurface()
    }

    private var activeModelTitle: String {
        appState.activeModel == "none" ? "No model loaded" : appState.activeModel
    }

    private var speedLabel: String {
        appState.lastMetrics.decodeTokensPerSecond > 0
            ? String(format: "%.2f tok/s", appState.lastMetrics.decodeTokensPerSecond)
            : "0.00 tok/s"
    }

    private var memoryLabel: String {
        if appState.lastMetrics.memoryPeakMb > 0 {
            return "\(appState.lastMetrics.memoryPeakMb) MB"
        }
        if appState.backendInfo.residentMemoryMb > 0 {
            return "\(appState.backendInfo.residentMemoryMb) MB"
        }
        return "n/a"
    }

    private var replyText: String {
        appState.lastReply.isEmpty && appState.canCancelChat
            ? "Waiting for first token..."
            : appState.lastReply
    }
}

private struct CapabilityBadge: View {
    var title: String
    var emphasized: Bool

    var body: some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(emphasized ? Palette.blue : Palette.ink)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(emphasized ? Palette.blueWash : Palette.chipNeutral)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .fixedSize(horizontal: true, vertical: true)
    }
}

private struct WrappingChipLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var maxUsedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += lineHeight + lineSpacing
                lineHeight = 0
            }
            maxUsedWidth = max(maxUsedWidth, currentX + size.width)
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }

        return CGSize(width: maxWidth.isFinite ? maxWidth : maxUsedWidth, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: ProposedViewSize(size))
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

private struct SectionHeader: View {
    var title: String
    var subtitle: String
    var systemImage: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Palette.blue)
                .frame(width: 28, height: 28)
                .background(Palette.blueWash)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Palette.ink)
                Text(subtitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.muted)
            }
            Spacer()
        }
    }
}

private struct StatusPill: View {
    var title: String
    var systemImage: String
    var tint: Color

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.bold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(tint.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct OperationBanner: View {
    var operation: MobileCoreOperation
    var isCancelling: Bool
    var onCancel: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.surface)
                ProgressView()
                    .tint(Palette.blue)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 3) {
                Label(operation.title, systemImage: operation.systemImage)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Palette.ink)
                Text(operation.detail)
                    .font(.caption)
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if let onCancel {
                Button {
                    onCancel()
                } label: {
                    Label(isCancelling ? "Cancelling" : "Cancel", systemImage: "xmark")
                        .font(.caption.weight(.bold))
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(Palette.blue)
                .disabled(isCancelling)
            }
        }
        .padding(12)
        .background(Palette.surface.opacity(0.86))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Palette.stroke)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct MetricCard: View {
    var title: String
    var value: String
    var caption: String
    var systemImage: String
    var tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(tint)
                Text(title.uppercased())
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }
            Text(value)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(caption)
                .font(.caption2)
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
        .padding(12)
        .background(Palette.surface)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Palette.stroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct ControlTile: View {
    var title: String
    var subtitle: String
    var systemImage: String
    var tint: Color
    var isDisabled: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconBadge(systemImage: systemImage, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Palette.chipNeutral)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.50 : 1)
    }
}

private struct ModelRow: View {
    var model: ModelMetadata
    var isBusy: Bool
    var onLoad: () -> Void
    var onSetDefault: () -> Void
    var onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                IconBadge(
                    systemImage: model.loaded ? "checkmark.circle.fill" : "cube",
                    tint: model.loaded ? Palette.mintDark : Palette.blue
                )

                VStack(alignment: .leading, spacing: 7) {
                    Text(model.fileName)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(2)
                        .truncationMode(.middle)

                    FlowLayout {
                        if model.isDefault {
                            Tag(text: "Default")
                        }
                        Tag(text: model.parameterLabel)
                        Tag(text: model.quantization)
                        Tag(text: model.sizeLabel)
                        Tag(text: model.architecture)
                    }
                }

                Spacer(minLength: 8)
            }

            HStack(spacing: 8) {
                Button {
                    onLoad()
                } label: {
                    Label(model.loaded ? "Loaded" : "Load", systemImage: model.loaded ? "checkmark" : "arrow.right")
                        .font(.caption.weight(.bold))
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(model.loaded ? Palette.mintDark : Palette.blue)
                .disabled(isBusy || model.loaded)

                Button {
                    onSetDefault()
                } label: {
                    Label(model.isDefault ? "Default" : "Set Default", systemImage: model.isDefault ? "star.fill" : "star")
                        .font(.caption.weight(.bold))
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(Palette.lavender)
                .disabled(isBusy || model.isDefault)

                Spacer()

                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.red)
                .disabled(isBusy || model.loaded)
                .accessibilityLabel(model.loaded ? "Unload before deleting" : "Delete \(model.fileName)")
            }
        }
        .padding(.vertical, 12)
    }
}

private struct StatTile: View {
    var title: String
    var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(Palette.muted)
            Text(value)
                .font(.title3.weight(.bold))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.64)
        }
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        .padding(12)
        .background(Palette.blueWash.opacity(0.72))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct Tag: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Palette.mintPale)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private struct IconBadge: View {
    var systemImage: String
    var tint: Color

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: 34, height: 34)
            .background(tint.opacity(0.13))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct EmptyState: View {
    var title: String
    var subtitle: String
    var systemImage: String

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(systemImage: systemImage, tint: Palette.sky)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Palette.ink)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Palette.muted)
                    .lineLimit(2)
            }
            Spacer()
        }
        .padding(14)
        .background(Palette.blueWash.opacity(0.7))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct FlowLayout<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                content
            }
            VStack(alignment: .leading, spacing: 6) {
                content
            }
        }
    }
}

private enum Palette {
    private static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    static let background = adaptive(
        light: UIColor(red: 0.973, green: 0.980, blue: 0.988, alpha: 1.0), // #F8FAFC
        dark: UIColor(red: 0.043, green: 0.071, blue: 0.125, alpha: 1.0)   // #0B1220
    )
    static let surface = adaptive(
        light: UIColor.white,
        dark: UIColor(red: 0.075, green: 0.118, blue: 0.196, alpha: 1.0)   // #131E32
    )
    static let ink = adaptive(
        light: UIColor(red: 0.059, green: 0.090, blue: 0.165, alpha: 1.0), // #0F172A
        dark: UIColor(red: 0.945, green: 0.961, blue: 0.976, alpha: 1.0)   // #F1F5F9
    )
    static let muted = adaptive(
        light: UIColor(red: 0.392, green: 0.455, blue: 0.545, alpha: 1.0), // #64748B
        dark: UIColor(red: 0.580, green: 0.639, blue: 0.722, alpha: 1.0)   // #94A3B8
    )
    static let stroke = adaptive(
        light: UIColor(red: 0.886, green: 0.910, blue: 0.941, alpha: 1.0), // #E2E8F0
        dark: UIColor(red: 0.141, green: 0.204, blue: 0.302, alpha: 1.0)   // #24344D
    )
    static let chipNeutral = adaptive(
        light: UIColor(red: 0.945, green: 0.961, blue: 0.976, alpha: 1.0), // #F1F5F9
        dark: UIColor(red: 0.114, green: 0.165, blue: 0.255, alpha: 1.0)   // #1D2A41
    )
    static let mintDark = adaptive(
        light: UIColor(red: 0.059, green: 0.616, blue: 0.478, alpha: 1.0), // #0F9D7A
        dark: UIColor(red: 0.204, green: 0.827, blue: 0.600, alpha: 1.0)   // #34D399
    )
    static let mintPale = adaptive(
        light: UIColor(red: 0.925, green: 0.992, blue: 0.961, alpha: 1.0),
        dark: UIColor(red: 0.067, green: 0.188, blue: 0.169, alpha: 1.0)
    )
    static let sky = adaptive(
        light: UIColor(red: 0.055, green: 0.647, blue: 0.914, alpha: 1.0),
        dark: UIColor(red: 0.220, green: 0.741, blue: 0.973, alpha: 1.0)
    )
    static let blue = adaptive(
        light: UIColor(red: 0.145, green: 0.388, blue: 0.922, alpha: 1.0), // #2563EB
        dark: UIColor(red: 0.376, green: 0.647, blue: 0.980, alpha: 1.0)   // #60A5FA
    )
    static let lavender = adaptive(
        light: UIColor(red: 0.486, green: 0.227, blue: 0.929, alpha: 1.0),
        dark: UIColor(red: 0.655, green: 0.545, blue: 0.980, alpha: 1.0)
    )
    static let mintWash = adaptive(
        light: UIColor(red: 0.941, green: 0.992, blue: 0.976, alpha: 1.0),
        dark: UIColor(red: 0.059, green: 0.149, blue: 0.141, alpha: 1.0)
    )
    static let blueWash = adaptive(
        light: UIColor(red: 0.937, green: 0.965, blue: 1.000, alpha: 1.0),
        dark: UIColor(red: 0.071, green: 0.137, blue: 0.231, alpha: 1.0)
    )
    static let lavenderWash = adaptive(
        light: UIColor(red: 0.961, green: 0.953, blue: 1.000, alpha: 1.0),
        dark: UIColor(red: 0.118, green: 0.102, blue: 0.220, alpha: 1.0)
    )
    static let primaryButtonForeground = Color.white
}

private extension View {
    func sectionSurface() -> some View {
        self
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Palette.stroke, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
