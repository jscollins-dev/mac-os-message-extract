import SwiftUI
import AppKit
import ImageIO

struct MessageBubble: View {
    let message: ChatMessage
    let contactName: String

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if message.isFromMe {
                Spacer(minLength: 60)
                metaLabel
                bubbleColumn
            } else {
                bubbleColumn
                metaLabel
                Spacer(minLength: 60)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
    }

    /// Bubble + optional sender label above + optional reaction strip below.
    @ViewBuilder
    private var bubbleColumn: some View {
        VStack(alignment: message.isFromMe ? .trailing : .leading, spacing: 2) {
            if let sender = message.senderName, !message.isFromMe {
                Text(sender)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 12)
            }
            bubble
            if !message.reactions.isEmpty {
                reactionStrip
                    .padding(.horizontal, 8)
            }
        }
    }

    @ViewBuilder
    private var bubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(message.attachments.enumerated()), id: \.offset) { _, att in
                attachmentView(att)
            }
            if !message.text.isEmpty {
                Text(message.text)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, bubblePadding)
        .padding(.vertical, bubblePadding)
        .background(message.isFromMe ? Color.blue : Color(nsColor: .controlBackgroundColor))
        .foregroundStyle(message.isFromMe ? .white : .primary)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// Attachments-only messages get tighter padding so the image fills the
    /// bubble; mixed content keeps the standard text padding.
    private var bubblePadding: CGFloat {
        (message.text.isEmpty && message.attachments.contains(where: { $0.isImage })) ? 4 : 8
    }

    @ViewBuilder
    private func attachmentView(_ att: MessageAttachment) -> some View {
        if att.isImage {
            AttachmentImageView(path: att.path)
        } else {
            HStack(spacing: 6) {
                Image(systemName: attachmentIconName(for: att))
                Text(att.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.secondary.opacity(0.15))
            )
        }
    }

    private func attachmentIconName(for att: MessageAttachment) -> String {
        guard let mime = att.mimeType else { return "paperclip" }
        if mime.hasPrefix("video/") { return "video" }
        if mime.hasPrefix("audio/") { return "waveform" }
        if mime.hasPrefix("image/") { return "photo" }
        return "doc"
    }

    private var reactionStrip: some View {
        HStack(spacing: 4) {
            ForEach(Array(message.reactions.enumerated()), id: \.offset) { _, r in
                reactionBadge(r)
            }
        }
    }

    private func reactionBadge(_ r: MessageReaction) -> some View {
        let tip = r.isFromMe
            ? "\(r.kind.label) by Me"
            : "\(r.kind.label) by \(r.senderName ?? "Them")"
        return Text(r.kind.emoji)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        Capsule().stroke(Color.secondary.opacity(0.25), lineWidth: 0.5)
                    )
            )
            .help(tip)
    }

    private var metaLabel: some View {
        VStack(alignment: message.isFromMe ? .trailing : .leading, spacing: 2) {
            Text(Self.timeFormatter.string(from: message.date))
                .font(.caption2)
                .foregroundStyle(.tertiary)
            if message.service != "iMessage" {
                Text(message.service)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }
}

/// Lazily loads an attachment image off the main thread and downsamples it
/// with ImageIO so a 12-megapixel photo doesn't stall scrolling.
struct AttachmentImageView: View {
    let path: String
    @State private var image: NSImage?
    @State private var failed = false

    // 640px pixel budget covers a 320pt bubble on retina without wasting RAM.
    private static let maxPixelSize: CGFloat = 640

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else if failed {
                placeholder(icon: "photo.trianglebadge.exclamationmark")
            } else {
                placeholder(icon: "photo")
                    .overlay(ProgressView().controlSize(.small))
            }
        }
        .frame(maxWidth: 320, maxHeight: 320)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task(id: path) {
            if let cached = ImageCache.cached(path: path) {
                image = cached
                return
            }
            let loaded = await ImageCache.load(path: path, maxPixelSize: Self.maxPixelSize)
            if loaded == nil { failed = true }
            image = loaded
        }
    }

    private func placeholder(icon: String) -> some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.12))
            .frame(width: 200, height: 150)
            .overlay(
                Image(systemName: icon)
                    .foregroundStyle(.secondary)
            )
    }
}

/// In-memory cache of decoded thumbnails, keyed by absolute path.
/// Loads run on a background queue so scrolling stays smooth.
enum ImageCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 256
        return c
    }()
    private static let queue = DispatchQueue(
        label: "ImageCache.load",
        qos: .userInitiated,
        attributes: .concurrent
    )

    static func cached(path: String) -> NSImage? {
        cache.object(forKey: path as NSString)
    }

    static func load(path: String, maxPixelSize: CGFloat) async -> NSImage? {
        if let hit = cached(path: path) { return hit }
        return await withCheckedContinuation { cont in
            queue.async {
                let img = decodeThumbnail(path: path, maxPixelSize: maxPixelSize)
                if let img { cache.setObject(img, forKey: path as NSString) }
                cont.resume(returning: img)
            }
        }
    }

    private static func decodeThumbnail(path: String, maxPixelSize: CGFloat) -> NSImage? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let url = URL(fileURLWithPath: path) as CFURL
        guard let src = CGImageSourceCreateWithURL(url, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}
