import DiaryDomain
import SwiftUI

struct AttachmentBlock: View {
    let block: DiaryBlock
    let previous: DiaryBlock?
    let next: DiaryBlock?
    let previewRows: [DiaryImages.Row]?
    let measure: PaperMeasure
    let editing: Bool
    let vault: MediaVault
    let playback: DiaryPlayback
    let editCaption: () -> Void
    let viewImage: (MediaFile) -> Void
    let change: (AttachmentEdit) -> Void

    var body: some View {
        if block.kind == .audio {
            ForEach(block.assets) { file in
                DiaryAudioClip(file: file, vault: vault, deck: playback)
                    .frame(maxWidth: measure.single)
                    .contextMenu { if editing { actions(for: file) } }
            }
        } else {
            let rows = previewRows ?? measure.rows(for: block)
            VStack(spacing: DiaryImages.gap) {
                ForEach(rows.indices, id: \.self) { row in
                    imageRow(rows[row])
                }
            }
        }
    }

    private func imageRow(_ row: DiaryImages.Row) -> some View {
        HStack(spacing: DiaryImages.gap) {
            ForEach(row.photos) { file in
                Button {
                    viewImage(file)
                } label: {
                    DiaryThumbnail(file: file, vault: vault,
                                   size: CGSize(width: row.height * DiaryImages.ratio(file), height: row.height),
                                   drawing: block.kind == .drawing, preview: previewRows != nil)
                }
                .buttonStyle(PaperTapStyle())
                .accessibilityLabel(block.kind == .drawing ? "查看手绘" : "查看照片")
                .accessibilityIdentifier(block.kind == .drawing ? "media.drawing" : "media.photo")
                .contextMenu { if editing { actions(for: file) } }
            }
        }
    }

    @ViewBuilder
    private func actions(for file: MediaFile) -> some View {
        if block.supportsCaption {
            Button(block.caption.isEmpty ? "添加图注" : "编辑图注",
                   systemImage: "text.aligncenter", action: editCaption)
                .accessibilityIdentifier("media.caption")
        }
        if block.kind == .photo, block.assets.count > 1 {
            if block.assets.first?.id != file.id {
                Button("组内前移", systemImage: "arrow.left") { change(.movePhoto(file.id, -1)) }
            }
            if block.assets.last?.id != file.id {
                Button("组内后移", systemImage: "arrow.right") { change(.movePhoto(file.id, 1)) }
            }
            Button("拆开这组照片", systemImage: "rectangle.split.2x1") { change(.separatePhotos) }
        }
        if previous?.kind == .photo, block.kind == .photo {
            Button("与上方照片成组", systemImage: "rectangle.stack") { change(.joinPrevious) }
        }
        if let previous, !previous.isEmpty {
            Button("上移", systemImage: "arrow.up") { change(.move(-1)) }
        }
        if let next, !next.isEmpty {
            Button("下移", systemImage: "arrow.down") { change(.move(1)) }
        }
        Button("在前面写", systemImage: "text.append") { change(.insertText(after: false)) }
        Button("在后面写", systemImage: "text.insert") { change(.insertText(after: true)) }
        Button("移除", systemImage: "trash", role: .destructive) { change(.remove(file.id)) }
    }
}
