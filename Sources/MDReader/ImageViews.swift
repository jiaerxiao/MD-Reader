import SwiftUI
import AppKit
import MarkdownUI
import UniformTypeIdentifiers

struct ReaderImageProvider: ImageProvider {
    func makeImage(url: URL?) -> some View { DocumentImage(url: url).id(url) }
}

struct ReaderInlineImageProvider: InlineImageProvider {
    func image(with url: URL, label: String) async throws -> Image {
        let thumbnail = try await ImageStore.shared.thumbnail(url)
        return Image(decorative: thumbnail, scale: 1)
    }
}

extension ImageStore {
    func thumbnail(_ url: URL) async throws -> CGImage {
        try await load(url).thumbnail()
    }
}

private struct DocumentImage: View {
    let url: URL?
    @State private var image: CGImage?
    @State private var failure: String?
    @State private var stale = false
    @State private var preview = false
    @State private var visible = false
    @State private var retry = 0
    @State private var completedRetry = -1
    @State private var displayWidth: CGFloat = 820

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let image {
                Button { preview = true } label: {
                    Image(decorative: image, scale: 1)
                        .resizable().scaledToFit()
                        .frame(maxWidth: displayWidth)
                        .background(Color(nsColor: .lightGray).opacity(0.18))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain).help("点击预览图片")
                if let failure { Text(failure).font(.caption).foregroundStyle(.secondary) }
                if stale {
                    HStack {
                        Text("正在显示离线缓存").font(.caption).foregroundStyle(.secondary)
                        Button("重试") { retry += 1 }
                    }
                }
            } else if let failure {
                VStack(alignment: .leading, spacing: 8) {
                    Label("图片无法显示", systemImage: "photo.badge.exclamationmark")
                    Text(failure).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("重试") { retry += 1 }
                        if let url {
                            Button("外部打开") { NSWorkspace.shared.open(url) }
                        }
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            } else {
                HStack { ProgressView().controlSize(.small); Text("正在加载图片…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
        }
        .onGeometryChange(for: Bool.self) { geometry in
            let rect = geometry.frame(in: .global)
            // onGeometryChange 的 transform 是 Sendable 闭包，但始终在主线程调用；
            // 这里访问主 actor 隔离的 AppKit 属性需显式断言。
            let height = MainActor.assumeIsolated {
                NSApp.keyWindow?.contentView?.bounds.height ?? 900
            }
            return rect.maxY > -300 && rect.minY < height + 300
        } action: { visible = $0 }
        .task(id: "\(url?.absoluteString ?? "")|\(visible)|\(retry)") {
            guard visible, image == nil || completedRetry != retry else { return }
            guard let url else { failure = "图片地址无效"; return }
            failure = nil
            do {
                let result = try await ImageStore.shared.displayImage(url, force: retry > 0)
                try Task.checkCancellation()
                image = result.image
                displayWidth = CGFloat(min(result.width, 820))
                stale = result.stale
                completedRetry = retry
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
        .sheet(isPresented: $preview) {
            if let url { ImagePreview(url: url) }
        }
    }
}

struct DisplayImage: @unchecked Sendable {
    // CGImage is immutable; decoding occurs inside the image-store actor.
    let image: CGImage
    let width: Int
    let stale: Bool
}
extension ImageStore {
    func displayImage(_ url: URL, force: Bool) async throws -> DisplayImage {
        let asset = try await load(url, force: force)
        return try DisplayImage(image: asset.thumbnail(), width: asset.width, stale: asset.stale)
    }
}

private struct ImagePreview: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var asset: ImageAsset?
    @State private var image: NSImage?
    @State private var scale = 1.0
    @State private var fit = true
    @State private var error: String?
    @State private var saving = false
    @State private var loadFailed = false
    @State private var retry = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(url.lastPathComponent.isEmpty ? "图片预览" : url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("适应窗口") { fit = true }
                Button("原始尺寸") { fit = false; scale = 1 }
                Button { fit = false; scale = max(0.1, scale / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }
                Button { fit = false; scale = min(4, scale * 1.25) } label: { Image(systemName: "plus.magnifyingglass") }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(12)
            Divider()
            GeometryReader { geometry in
                if let image, let asset {
                    let factor = fit ? min(1, min(geometry.size.width / CGFloat(asset.width), geometry.size.height / CGFloat(asset.height))) : scale
                    ScrollView([.horizontal, .vertical]) {
                        NativePreviewImage(image: image)
                            .frame(width: CGFloat(asset.width) * factor, height: CGFloat(asset.height) * factor)
                            .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                    }
                } else if loadFailed {
                    VStack(spacing: 12) {
                        Text("图片加载失败").foregroundStyle(.secondary)
                        Button("重试") { retry += 1 }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.background(Color(nsColor: .lightGray).opacity(0.2))
            Divider()
            HStack {
                if let asset { Text("\(asset.width) × \(asset.height)").font(.caption).foregroundStyle(.secondary) }
                if url.isFileURL {
                    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                Spacer()
                Button("复制图片") {
                    guard let asset else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setData(asset.data, forType: NSPasteboard.PasteboardType(asset.type))
                }.disabled(asset == nil)
                Button(saving ? "正在保存…" : "另存为…", action: save).disabled(asset == nil || saving)
            }.padding(12)
        }
        .frame(width: 820, height: 600)
        .task(id: retry) {
            loadFailed = false
            do {
                let loaded = try await ImageStore.shared.load(url, force: retry > 0)
                try Task.checkCancellation()
                asset = loaded
                image = NSImage(data: loaded.data)
                if image == nil { throw ImageFailure.invalid }
            } catch {
                if !Task.isCancelled {
                    self.error = error.localizedDescription
                    loadFailed = true
                }
            }
        }
        .alert("图片操作失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func save() {
        guard let asset else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(asset.type) ?? .image]
        let stem = url.deletingPathExtension().lastPathComponent
        panel.nameFieldStringValue = (stem.isEmpty ? "图片" : stem) + "." + asset.fileExtension
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        saving = true
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try asset.data.write(to: destination, options: .atomic)
                }.value
            } catch { self.error = error.localizedDescription }
            saving = false
        }
    }
}

private struct NativePreviewImage: NSViewRepresentable {
    let image: NSImage
    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleAxesIndependently
        view.animates = true
        return view
    }
    func updateNSView(_ view: NSImageView, context: Context) { view.image = image }
}

struct ImageCacheSettings: View {
    @State private var bytes = 0
    @State private var busy = false
    @State private var message: String?
    var body: some View {
        Form {
            LabeledContent("图片缓存", value: ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
            Text("容量上限 200 MB，自动清理最久未使用的图片。清空缓存不会删除本地原图或另存的文件。")
                .font(.callout).foregroundStyle(.secondary)
            Button(busy ? "正在清理…" : "清空图片缓存") {
                busy = true
                Task {
                    do {
                        try await ImageStore.shared.clear()
                        bytes = try await ImageStore.shared.size()
                        message = "图片缓存已清空"
                    } catch { message = error.localizedDescription }
                    busy = false
                }
            }.disabled(busy)
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(24).frame(width: 420)
        .task {
            do { bytes = try await ImageStore.shared.size() }
            catch { message = error.localizedDescription }
        }
    }
}
