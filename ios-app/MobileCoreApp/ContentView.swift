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
                    endpointsSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 20)
            }
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("TuiMa")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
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
                            .foregroundStyle(Palette.deepInk)
                        Text("Ma")
                            .foregroundStyle(Palette.blue)
                    }
                    .font(.system(size: 30, weight: .black, design: .rounded))

                    Text("MobileCore v2")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(alignment: .top, spacing: 6) {
                    VStack(alignment: .trailing, spacing: 5) {
                        StatusPill(
                            title: appState.isServerRunning ? "API online" : "API offline",
                            systemImage: appState.isServerRunning ? "bolt.horizontal.circle.fill" : "bolt.horizontal.circle",
                            tint: appState.isServerRunning ? Palette.cyan : Palette.muted,
                            background: appState.isServerRunning ? Palette.cyanPale : Palette.surfaceSubtle
                        )
                        StatusPill(
                            title: appState.acceleratorLabel,
                            systemImage: appState.backendInfo.accelerator == "metal" ? "sparkles" : "cpu",
                            tint: appState.backendInfo.accelerator == "metal" ? Palette.blue : Palette.ink,
                            background: appState.backendInfo.accelerator == "metal" ? Palette.blueWash : Palette.surfaceSubtle
                        )
                    }

                    Button {
                        appState.refreshModels()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                            .frame(width: 34, height: 34)
                            .background(Palette.surfaceSubtle)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .frame(minWidth: 36, minHeight: 36)
                    .disabled(appState.isBusy)
                    .opacity(appState.isBusy ? 0.5 : 1)
                    .accessibilityLabel("Refresh models and runtime status")
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(activeModelTitle)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(Palette.deepInk)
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
        .sectionSurface()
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
                tint: Palette.cyan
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
                tint: appState.isServerRunning ? Palette.cyan : Palette.muted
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
                .frame(maxWidth: .infinity, minHeight: 46)
            }
            .buttonStyle(PrimaryActionButtonStyle())
            .disabled(appState.isBusy || (appState.activeModel == "none" && appState.models.isEmpty))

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
                    tint: appState.isServerRunning ? Palette.danger : Palette.cyan,
                    isDisabled: appState.isBusy
                ) {
                    appState.isServerRunning ? appState.stopServer() : appState.startServer()
                }

                ControlTile(
                    title: appState.copiedToastVisible ? "Copied!" : "Copy API Config",
                    subtitle: "v2 URL + curl",
                    systemImage: appState.copiedToastVisible ? "checkmark.circle.fill" : "doc.on.doc",
                    tint: appState.copiedToastVisible ? Palette.cyan : Palette.ink,
                    isDisabled: false
                ) {
                    appState.copyAPIConfig()
                }

                ControlTile(
                    title: "Test Chat",
                    subtitle: appState.activeModel == "none" ? "Load first" : "64 tokens stream",
                    systemImage: "message.badge.waveform",
                    tint: Palette.blue,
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
                            Rectangle()
                                .fill(Palette.divider)
                                .frame(height: 0.5)
                                .padding(.leading, 46)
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
            LazyVGrid(columns: actionColumns, spacing: 8) {
                StatTile(title: "Tok/s", value: String(format: "%.2f", appState.lastMetrics.decodeTokensPerSecond))
                StatTile(title: "TTFT", value: "\(appState.lastMetrics.firstTokenMs) ms")
                StatTile(title: "Decode", value: "\(appState.lastMetrics.decodeMs) ms")
                StatTile(title: "Total", value: "\(appState.lastMetrics.totalMs) ms")
            }
            .animation(nil, value: appState.lastMetrics.totalMs)
            .animation(nil, value: appState.lastMetrics.decodeMs)
            .animation(nil, value: appState.lastMetrics.firstTokenMs)
        }
        .sectionSurface()
    }

    private var replySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SectionHeader(
                    title: "Reply",
                    subtitle: appState.canCancelChat ? "Streaming output" : "Generated text",
                    systemImage: "text.bubble"
                )

                if appState.canCancelChat {
                    HStack(spacing: 5) {
                        ProgressView()
                            .scaleEffect(0.7)
                            .tint(Palette.blue)
                        Text("Streaming")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Palette.blue)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Palette.blueWash)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }

                if !appState.lastReply.isEmpty {
                    Button {
                        appState.copyReply()
                    } label: {
                        Label(
                            appState.replyCopiedToastVisible ? "Copied" : "Copy",
                            systemImage: appState.replyCopiedToastVisible ? "checkmark" : "doc.on.doc"
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appState.replyCopiedToastVisible ? Palette.cyan : Palette.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(appState.replyCopiedToastVisible ? Palette.cyanPale : Palette.surfaceSubtle)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy reply text")
                }
            }

            Text(replyText)
                .font(.body)
                .foregroundStyle(Palette.ink)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Palette.surfaceSubtle)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .sectionSurface()
    }

    private var endpointsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Local API Endpoints",
                subtitle: "127.0.0.1:8080 loopback only",
                systemImage: "point.3.connected.trianglepath.dotted"
            )

            VStack(spacing: 0) {
                ForEach(Array(apiEndpoints.enumerated()), id: \.offset) { index, endpoint in
                    EndpointRow(endpoint: endpoint)
                    if index < apiEndpoints.count - 1 {
                        Rectangle()
                            .fill(Palette.divider)
                            .frame(height: 0.5)
                            .padding(.leading, 56)
                    }
                }
            }
        }
        .sectionSurface()
    }

    private var apiEndpoints: [APIEndpointSpec] {
        [
            APIEndpointSpec(method: "GET", path: "/health", summary: "Runtime & capabilities"),
            APIEndpointSpec(method: "GET", path: "/v1/models", summary: "Local GGUF inventory"),
            APIEndpointSpec(method: "POST", path: "/v1/chat/completions", summary: "SSE, tools & JSON"),
            APIEndpointSpec(method: "POST", path: "/v1/embeddings", summary: "L2-normalized vectors")
        ]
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

private struct APIEndpointSpec {
    var method: String
    var path: String
    var summary: String
}

private struct EndpointRow: View {
    var endpoint: APIEndpointSpec

    private var isPost: Bool {
        endpoint.method == "POST"
    }

    private var isEmbeddings: Bool {
        endpoint.path == "/v1/embeddings"
    }

    private var methodTint: Color {
        if isEmbeddings { return Palette.lavender }
        return isPost ? Palette.blue : Palette.cyan
    }

    private var methodWash: Color {
        if isEmbeddings { return Palette.lavenderWash }
        return isPost ? Palette.blueWash : Palette.cyanWash
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(endpoint.method)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(methodTint)
                .frame(width: 44, alignment: .center)
                .padding(.vertical, 4)
                .background(methodWash)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(endpoint.path)
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                    .foregroundStyle(Palette.deepInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(endpoint.summary)
                    .font(.caption2)
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 9)
    }
}

private struct PrimaryActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? Palette.onPrimary : Palette.muted)
            .background(isEnabled ? Palette.primaryFill : Palette.surfaceSubtle)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.99 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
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
            .background(emphasized ? Palette.blueWash : Palette.surfaceSubtle)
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
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Palette.blue)
                .frame(width: 28, height: 28)
                .background(Palette.blueWash)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Palette.deepInk)
                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct StatusPill: View {
    var title: String
    var systemImage: String
    var tint: Color
    var background: Color

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.bold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .fixedSize(horizontal: true, vertical: true)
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
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Label(operation.title, systemImage: operation.systemImage)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Palette.deepInk)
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
                        .foregroundStyle(Palette.danger)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Palette.dangerWash)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isCancelling)
            }
        }
        .padding(12)
        .background(Palette.surfaceSubtle)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
                .monospacedDigit()
                .foregroundStyle(Palette.deepInk)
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
                IconBadge(systemImage: systemImage, tint: isDisabled ? Palette.muted : tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(isDisabled ? Palette.muted : Palette.deepInk)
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
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Palette.surfaceSubtle)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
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
            HStack(alignment: .top, spacing: 12) {
                IconBadge(
                    systemImage: model.loaded ? "checkmark.circle.fill" : "cube",
                    tint: model.loaded ? Palette.cyan : Palette.blue
                )

                VStack(alignment: .leading, spacing: 6) {
                    Text(model.fileName)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Palette.deepInk)
                        .lineLimit(2)
                        .truncationMode(.middle)

                    WrappingChipLayout(spacing: 5, lineSpacing: 5) {
                        if model.loaded {
                            Tag(text: "Loaded", tint: Palette.cyan, background: Palette.cyanPale)
                        }
                        if model.isDefault {
                            Tag(text: "Default", tint: Palette.lavender, background: Palette.lavenderWash)
                        }
                        Tag(text: model.parameterLabel)
                        Tag(text: model.quantization)
                        Tag(text: model.sizeLabel)
                        Tag(text: model.architecture)
                    }
                }

                Spacer(minLength: 4)
            }

            HStack(spacing: 8) {
                Button {
                    onLoad()
                } label: {
                    Label(
                        model.loaded ? "Loaded" : "Load",
                        systemImage: model.loaded ? "checkmark" : "arrow.right"
                    )
                    .font(.caption.weight(.bold))
                    .foregroundStyle(model.loaded ? Palette.cyan : Palette.blue)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(model.loaded ? Palette.cyanPale : Palette.blueWash)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isBusy || model.loaded)

                if !model.isDefault {
                    Button {
                        onSetDefault()
                    } label: {
                        Label("Set Default", systemImage: "star")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Palette.ink)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(Palette.surfaceSubtle)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }

                Spacer(minLength: 0)

                Menu {
                    Button {
                        onSetDefault()
                    } label: {
                        Label(
                            model.isDefault ? "Default model" : "Set as default",
                            systemImage: model.isDefault ? "star.fill" : "star"
                        )
                    }
                    .disabled(isBusy || model.isDefault)

                    Divider()

                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label("Delete \(model.sizeLabel)", systemImage: "trash")
                    }
                    .disabled(isBusy || model.loaded)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.ink)
                        .frame(width: 44, height: 36)
                        .background(Palette.surfaceSubtle)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .disabled(isBusy)
                .accessibilityLabel("More actions for \(model.fileName)")
            }
        }
        .padding(.vertical, 12)
    }
}

private struct StatTile: View {
    var title: String
    var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(Palette.muted)
            Text(value)
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(Palette.deepInk)
                .lineLimit(1)
                .minimumScaleFactor(0.64)
        }
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        .padding(12)
        .background(Palette.surfaceSubtle)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct Tag: View {
    var text: String
    var tint: Color = Palette.muted
    var background: Color = Palette.surfaceSubtle

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .fixedSize(horizontal: true, vertical: true)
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
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Palette.deepInk)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Palette.muted)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Palette.surfaceSubtle)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Converged SSOT Light + Dark Palette (Zero-Green, WCAG AA/AAA)
private enum Palette {
    private static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    private static func hex(_ value: UInt32, alpha: CGFloat = 1.0) -> UIColor {
        UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255.0,
            green: CGFloat((value >> 8) & 0xFF) / 255.0,
            blue: CGFloat(value & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    // Tier 0-3 surfaces & hairlines
    static let background = adaptive(light: hex(0xF8FAFC), dark: hex(0x0B1220))
    static let surface = adaptive(light: hex(0xFFFFFF), dark: hex(0x131E32))
    static let surfaceSubtle = adaptive(light: hex(0xF1F5F9), dark: hex(0x1B2942))
    static let stroke = adaptive(light: hex(0xE2E8F0), dark: hex(0x24344D))
    static let divider = adaptive(light: hex(0xEDF2F7), dark: hex(0x1E2D45))

    // Typography inks
    static let deepInk = adaptive(light: hex(0x0F172A), dark: hex(0xF1F5F9))
    static let ink = adaptive(light: hex(0x334155), dark: hex(0xCBD5E1))
    static let muted = adaptive(light: hex(0x526075), dark: hex(0x94A3B8))

    // Primary CTA
    static let primaryFill = adaptive(light: hex(0x2563EB), dark: hex(0x60A5FA))
    static let onPrimary = adaptive(light: hex(0xFFFFFF), dark: hex(0x0B1220))

    // Brand & semantic accents (Arctic Cyan replaces legacy mint, zero green)
    static let blue = adaptive(light: hex(0x1D4ED8), dark: hex(0x60A5FA))
    static let blueWash = adaptive(light: hex(0xEFF6FF), dark: hex(0x132540))

    static let cyan = adaptive(light: hex(0x0E7490), dark: hex(0x22D3EE))
    static let cyanPale = adaptive(light: hex(0xECFEFF), dark: hex(0x12283A))
    static let cyanWash = adaptive(light: hex(0xF0F9FF), dark: hex(0x0F2032))

    static let sky = adaptive(light: hex(0x0369A1), dark: hex(0x38BDF8))

    static let lavender = adaptive(light: hex(0x6D28D9), dark: hex(0xA78BFA))
    static let lavenderWash = adaptive(light: hex(0xF5F3FF), dark: hex(0x1E1A38))

    static let danger = adaptive(light: hex(0xB91C1C), dark: hex(0xF87171))
    static let dangerWash = adaptive(light: hex(0xFEF2F2), dark: hex(0x351B25))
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
