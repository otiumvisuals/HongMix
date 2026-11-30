import SwiftUI
import AppKit
import QuickLookThumbnailing

/// A small 16:9 picture of a cue's file (Quick Look: a video frame, the image, or the audio file's icon),
/// loaded off the main thread and cached per file. Used in the Video Cue window and module rows.
struct CueThumbnail: View {
    let path: String
    let height: CGFloat
    @ViewState private var image: NSImage? = nil

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.45))
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            }
        }
        .frame(width: height * 16 / 9, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.12)))
        .task(id: path) { image = await CueThumbnails.shared.image(path) }
    }
}

final class CueThumbnails {
    static let shared = CueThumbnails()
    private let cache = NSCache<NSString, NSImage>()

    func image(_ path: String) async -> NSImage? {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: 96, height: 54),
                                               scale: 2, representationTypes: .all)   // .all: an icon when there is no picture (audio)
        let img: NSImage? = await withCheckedContinuation { done in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in done.resume(returning: rep?.nsImage) }
        }
        if let img { cache.setObject(img, forKey: path as NSString) }
        return img
    }
}
