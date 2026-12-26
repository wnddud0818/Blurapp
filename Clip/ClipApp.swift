import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Garim App Clip: one photo, automatic face mosaic, share only the flattened result.
// Shares the engine with the app: Garim/PhotoEngine.swift, Garim/Effects.swift, Garim/SubjectMap.swift.
// No photo library permission (system picker only) and no network access.

@main
struct GarimClipApp: App {
    var body: some Scene {
        WindowGroup {
            ClipRootView()
        }
    }
}

// MARK: - Model

enum ClipError: LocalizedError {
    case tooLarge, missingSample, shareUnavailable

    var errorDescription: String? {
        switch self {
        case .tooLarge: return "사진이 너무 커요. 더 작은 사진을 골라 주세요."
        case .missingSample: return "예시 사진(sample.jpg)을 찾지 못했어요."
        case .shareUnavailable: return "공유 화면을 열지 못했어요. 다시 시도해 주세요."
        }
    }
}

@MainActor
final class ClipModel: ObservableObject {
    enum Phase: Equatable {
        case empty, loading, ready
        case failed(String)
    }

    static let maxBytes = 150 * 1024 * 1024
    static let effects: [MaskEffect] = [.pixel, .blur, .solid]

    @Published private(set) var phase: Phase = .empty
    @Published private(set) var imageSize: CGSize = .zero
    /// The latest flattened render, exactly what is shared.
    @Published private(set) var preview: UIImage?
    /// JPEG of `preview` without any metadata. Nil while a newer render is pending.
    @Published private(set) var shareData: Data?
    @Published private(set) var isRendering = false
    @Published private(set) var renderError: String?
    @Published private(set) var detectionFailed = false
    @Published private(set) var regions: [MaskRegion] = []
    @Published var effect: MaskEffect = .pixel {
        didSet { if effect != oldValue { scheduleRender() } }
    }

    private let engine = PhotoEngine()
    private var source: CGImage?
    private var loadTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?
    private var loadID = 0
    private var renderID = 0

    var activeCount: Int { regions.filter(\.active).count }
    var faceCount: Int { regions.filter { !$0.manual }.count }
    var canShare: Bool { phase == .ready && shareData != nil && !isRendering }

    func pick(_ item: PhotosPickerItem) {
        start {
            guard let data = try await item.loadTransferable(type: Data.self) else { throw PhotoError.unreadable }
            return data
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    /// UI tests: loads Bundle.main sample.jpg through the same pipeline as a picked photo.
    func loadBundledSample() {
        start {
            guard let url = Bundle.main.url(forResource: "sample", withExtension: "jpg") else {
                throw ClipError.missingSample
            }
            return try Data(contentsOf: url)
        }
    }
    #endif

    func cancelLoading() {
        guard phase == .loading else { return }
        loadTask?.cancel()
        loadID += 1
        reset(to: .empty)
    }

    func toggle(_ id: UUID) {
        guard let index = regions.firstIndex(where: { $0.id == id }) else { return }
        regions[index].active.toggle()
        scheduleRender()
    }

    func add(_ region: MaskRegion) {
        regions.append(region)
        scheduleRender()
    }

    func remove(_ id: UUID) {
        regions.removeAll { $0.id == id && $0.manual }
        scheduleRender()
    }

    // MARK: Loading

    private func start(_ fetch: @escaping () async throws -> Data) {
        loadTask?.cancel()
        loadID += 1
        let id = loadID
        reset(to: .loading)
        let engine = engine
        loadTask = Task { [weak self] in
            do {
                let data = try await fetch()
                try Task.checkCancellation()
                guard data.count <= ClipModel.maxBytes else { throw ClipError.tooLarge }
                // Downsamples to the upright 1,920px preview and runs Vision (CPU-only on the simulator).
                let opened = try await engine.open(data)
                try Task.checkCancellation()
                self?.finishLoading(opened, id: id)
            } catch is CancellationError {
            } catch {
                self?.failLoading(error, id: id)
            }
        }
    }

    private func finishLoading(_ opened: OpenedPhoto, id: Int) {
        guard id == loadID else { return }
        source = opened.source
        imageSize = CGSize(width: opened.source.width, height: opened.source.height)
        regions = opened.page.regions
        detectionFailed = opened.page.faceDetectionFailed
        phase = .ready
        scheduleRender()
    }

    private func failLoading(_ error: Error, id: Int) {
        guard id == loadID else { return }
        reset(to: .failed(Self.message(for: error)))
    }

    private func reset(to newPhase: Phase) {
        renderTask?.cancel()
        renderID += 1
        source = nil
        imageSize = .zero
        preview = nil
        shareData = nil
        regions = []
        detectionFailed = false
        renderError = nil
        isRendering = false
        phase = newPhase
    }

    // MARK: Rendering

    private func scheduleRender() {
        renderTask?.cancel()
        renderID += 1
        let id = renderID
        guard let source else { return }
        shareData = nil
        isRendering = true
        renderError = nil
        let plan = MaskPlan(style: MaskStyle(mode: .cover, effect: effect, strength: .regular), regions: regions)
        let engine = engine
        renderTask = Task { [weak self] in
            do {
                let output = try await engine.render(source, plan: plan).image
                try Task.checkCancellation()
                let jpeg = try await Task.detached(priority: .userInitiated) { try ClipJPEG.encode(output) }.value
                try Task.checkCancellation()
                self?.finishRender(output, jpeg: jpeg, id: id)
            } catch is CancellationError {
            } catch {
                self?.failRender(error, id: id)
            }
        }
    }

    private func finishRender(_ image: CGImage, jpeg: Data, id: Int) {
        guard id == renderID else { return }
        preview = UIImage(cgImage: image)
        shareData = jpeg
        isRendering = false
    }

    private func failRender(_ error: Error, id: Int) {
        guard id == renderID else { return }
        isRendering = false
        renderError = Self.message(for: error)
    }

    static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? PhotoError.render.errorDescription ?? "문제가 생겼어요."
    }
}

enum ClipJPEG {
    /// Encodes pixels only: no EXIF, GPS, thumbnails or auxiliary images.
    static func encode(_ image: CGImage) throws -> Data {
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw PhotoError.render }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImageDestinationEmbedThumbnail: false
        ]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw PhotoError.render }
        return bytes as Data
    }
}

@MainActor
enum ClipShareSheet {
    private static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ClipShare", isDirectory: true)
    }

    static func present(_ data: Data) throws {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: directory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("garim-mosaic.jpg")
        try data.write(to: url, options: [.atomic, .completeFileProtection])

        guard let root = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.rootViewController
        else {
            try? fileManager.removeItem(at: url)
            throw ClipError.shareUnavailable
        }
        var top = root
        while let next = top.presentedViewController { top = next }

        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        // Without an add-only usage description, "Save Image" would need library access the clip doesn't request.
        if Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryAddUsageDescription") == nil {
            controller.excludedActivityTypes = [.saveToCameraRoll]
        }
        controller.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: url)
        }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 80, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        top.present(controller, animated: true)
    }
}

// MARK: - Views

struct ClipRootView: View {
    @StateObject private var model = ClipModel()
    @State private var pickerItem: PhotosPickerItem?
    @State private var drawing = false
    @State private var reviewing = false
    @State private var confirmUncovered = false
    @State private var shareError: String?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("모자이크")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if model.phase == .ready {
                        ToolbarItem(placement: .topBarTrailing) {
                            PhotosPicker(selection: $pickerItem, matching: .images) {
                                Text("다른 사진")
                            }
                            .accessibilityIdentifier("clip.repick")
                        }
                    }
                }
        }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            drawing = false
            reviewing = false
            model.pick(item)
            pickerItem = nil
        }
        .task {
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-clipSample") {
                model.loadBundledSample()
            }
            #endif
        }
        .alert("가린 곳이 없어요", isPresented: $confirmUncovered) {
            Button("그대로 공유", role: .destructive) { share() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("얼굴이 보이는 상태로 공유돼요.")
        }
        .alert("공유하지 못했어요", isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
            Button("확인", role: .cancel) {}
        } message: {
            Text(shareError ?? "")
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .empty:
            intro(message: nil)
        case .failed(let message):
            intro(message: message)
        case .loading:
            VStack(spacing: 16) {
                ProgressView()
                    .controlSize(.large)
                Text("얼굴을 찾는 중…")
                    .font(.headline)
                Button("취소") { model.cancelLoading() }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("clip.cancel")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("clip.loading")
        case .ready:
            editor
        }
    }

    private func intro(message: String?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "person.crop.square.filled.and.at.rectangle")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("사진 속 얼굴을\n바로 가려요")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("사진 한 장을 고르면 얼굴을 자동으로 찾아 모자이크해요. 놓친 곳은 직접 추가하고, 확인한 뒤 공유하세요.")
                    .font(.body)
                    .foregroundStyle(.secondary)

                if let message {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityIdentifier("clip.error")
                }

                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label(message == nil ? "사진 고르기" : "다른 사진 고르기", systemImage: "photo.on.rectangle")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("clip.pick")

                Link("개인정보처리방침", destination: URL(string: "https://apps.wnddud.org/garim/privacy/")!)
                    .font(.footnote).frame(minHeight: 44)
                Label("사진은 기기 안에서만 처리돼요. 업로드하거나 보관함에 저장하지 않아요.", systemImage: "lock.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: Editor

    private var editor: some View {
        VStack(spacing: 12) {
            statusBanner
            PhotoStage(model: model, drawing: drawing, reviewing: reviewing)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 12)
            controls
        }
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var statusBanner: some View {
        let (text, icon, warning) = status
        return Label(text, systemImage: icon)
            .font(.subheadline)
            .foregroundStyle(warning ? Color.orange : Color.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .accessibilityIdentifier("clip.status")
    }

    private var status: (String, String, Bool) {
        if let error = model.renderError { return (error, "exclamationmark.triangle.fill", true) }
        if drawing { return ("가릴 곳을 사진 위에서 드래그하세요.", "hand.draw", false) }
        if reviewing { return ("이대로 공유돼요. 표시선은 포함되지 않아요.", "eye", false) }
        if model.detectionFailed {
            return ("일부 얼굴을 찾지 못했을 수 있어요. 놓친 곳은 직접 추가해 주세요.", "exclamationmark.triangle.fill", true)
        }
        if model.faceCount == 0 { return ("얼굴을 찾지 못했어요. 가릴 곳을 직접 추가해 주세요.", "person.fill.questionmark", true) }
        return ("얼굴 \(model.faceCount)개를 찾았어요. 눌러서 풀거나 다시 가려요.", "checkmark.circle.fill", false)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if !reviewing && !model.regions.isEmpty {
                RegionChips(model: model, disabled: drawing)
            }

            HStack(spacing: 10) {
                Button {
                    drawing.toggle()
                    if drawing { reviewing = false }
                } label: {
                    Label(drawing ? "완료" : "직접 추가", systemImage: drawing ? "checkmark" : "plus.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("clip.addRegion")

                Button {
                    reviewing.toggle()
                    if reviewing { drawing = false }
                } label: {
                    Label(reviewing ? "편집" : "결과 확인", systemImage: reviewing ? "pencil" : "eye")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("clip.review")
            }

            Picker("효과", selection: $model.effect) {
                ForEach(ClipModel.effects) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(drawing)
            .accessibilityIdentifier("clip.effect")

            Button {
                if model.activeCount == 0 { confirmUncovered = true } else { share() }
            } label: {
                HStack(spacing: 8) {
                    if model.isRendering {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                    Text(model.isRendering ? "적용 중…" : "공유하기")
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.canShare || drawing)
            .accessibilityHint("가림을 적용한 사진만 공유해요.")
            .accessibilityIdentifier("clip.share")
        }
        .padding(.horizontal, 16)
    }

    private func share() {
        guard model.canShare, let data = model.shareData else { return }
        do {
            try ClipShareSheet.present(data)
        } catch {
            shareError = ClipModel.message(for: error)
        }
    }
}

private func regionNames(_ regions: [MaskRegion]) -> [UUID: String] {
    var faces = 0, manual = 0
    var names: [UUID: String] = [:]
    for region in regions {
        if region.manual {
            manual += 1
            names[region.id] = "직접 \(manual)"
        } else {
            faces += 1
            names[region.id] = "얼굴 \(faces)"
        }
    }
    return names
}

struct PhotoStage: View {
    @ObservedObject var model: ClipModel
    let drawing: Bool
    let reviewing: Bool
    @State private var dragStart: CGPoint?
    @State private var dragEnd: CGPoint?

    var body: some View {
        GeometryReader { geometry in
            let fit = Self.fitted(model.imageSize, in: geometry.size)
            let names = regionNames(model.regions)
            ZStack(alignment: .topLeading) {
                if let preview = model.preview {
                    Image(uiImage: preview)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fit.width, height: fit.height)
                        .accessibilityLabel("가림을 적용한 사진")
                        .accessibilityIdentifier("clip.photo")
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(.secondarySystemBackground))
                        .frame(width: fit.width, height: fit.height)
                        .overlay(ProgressView())
                        .accessibilityLabel("가림을 적용하는 중")
                }

                if !reviewing && model.preview != nil {
                    ForEach(Array(model.regions.enumerated()), id: \.element.id) { index, region in
                        regionMark(region, name: names[region.id] ?? "", index: index, in: fit)
                    }
                }

                if drawing {
                    drawLayer(fit)
                }
            }
            .frame(width: fit.width, height: fit.height)
            .clipped()
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
    }

    private func regionMark(_ region: MaskRegion, name: String, index: Int, in size: CGSize) -> some View {
        let rect = region.displayRect(in: size)
        return Button {
            model.toggle(region.id)
        } label: {
            Rectangle()
                .strokeBorder(region.active ? Color.yellow : Color.white,
                              style: StrokeStyle(lineWidth: 2, dash: region.active ? [] : [5, 4]))
                .background(Color.black.opacity(region.active ? 0.001 : 0.15))
                .shadow(color: .black.opacity(0.5), radius: 1)
        }
        .buttonStyle(.plain)
        .frame(width: max(rect.width, 1), height: max(rect.height, 1))
        .offset(x: rect.minX, y: rect.minY)
        .disabled(drawing)
        .accessibilityLabel(name)
        .accessibilityValue(region.active ? "가림" : "보임")
        .accessibilityHint(region.active ? "두 번 탭하면 가림을 풀어요." : "두 번 탭하면 다시 가려요.")
        .accessibilityIdentifier("clip.region.\(index)")
    }

    private func drawLayer(_ size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.12)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .local)
                        .onChanged { value in
                            dragStart = value.startLocation
                            dragEnd = value.location
                        }
                        .onEnded { value in
                            if let region = MaskRegion.drawn(from: value.startLocation, to: value.location, in: size) {
                                model.add(region)
                            }
                            dragStart = nil
                            dragEnd = nil
                        }
                )
            if let start = dragStart, let end = dragEnd {
                let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                                  width: abs(end.x - start.x), height: abs(end.y - start.y))
                Rectangle()
                    .strokeBorder(Color.yellow, lineWidth: 2)
                    .background(Color.yellow.opacity(0.2))
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityElement()
        .accessibilityLabel("가릴 곳 그리기")
        .accessibilityHint("사진 위를 드래그해 가릴 영역을 그려요.")
        .accessibilityAction(named: "가운데에 영역 추가") {
            model.add(MaskRegion(box: CGRect(x: 0.35, y: 0.35, width: 0.3, height: 0.3), manual: true))
        }
        .accessibilityIdentifier("clip.drawLayer")
    }

    static func fitted(_ image: CGSize, in container: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0, container.width > 0, container.height > 0 else {
            return CGSize(width: max(container.width, 1), height: max(container.height, 1))
        }
        let scale = min(container.width / image.width, container.height / image.height)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }
}

struct RegionChips: View {
    @ObservedObject var model: ClipModel
    let disabled: Bool

    var body: some View {
        let names = regionNames(model.regions)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.regions) { region in
                    let name = names[region.id] ?? ""
                    Button {
                        model.toggle(region.id)
                    } label: {
                        Label(name, systemImage: region.active ? "eye.slash.fill" : "eye")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(region.active ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground),
                                        in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if region.manual {
                            Button("삭제", systemImage: "trash", role: .destructive) { model.remove(region.id) }
                        }
                    }
                    .accessibilityLabel(name)
                    .accessibilityValue(region.active ? "가림" : "보임")
                    .accessibilityHint(region.active ? "두 번 탭하면 가림을 풀어요." : "두 번 탭하면 다시 가려요.")
                    .accessibilityActions {
                        if region.manual {
                            Button("삭제") { model.remove(region.id) }
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .disabled(disabled)
        .accessibilityIdentifier("clip.regions")
    }
}
