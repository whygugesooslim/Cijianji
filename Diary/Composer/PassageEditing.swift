import DiaryDomain
import Foundation

struct InsertionPoint {
    let passageID: UUID
    let blockID: UUID
    let offset: Int
}

/// Split the text once. Each successful item immediately becomes part of the draft,
/// even when a later selection still needs to download from Photos.
struct PhotoImport {
    let id = UUID()
    let anchor: InsertionPoint
    let began: Date
    private(set) var tailID: UUID?
    private(set) var completed = 0
    private(set) var failed = false

    @MainActor @discardableResult
    mutating func append(_ file: MediaFile?, to passage: inout Passage) -> Bool {
        completed += 1
        guard let file, passage.id == anchor.passageID else { failed = true; return false }
        if let tailID {
            guard let tail = passage.blocks.firstIndex(where: { $0.id == tailID }),
                  tail > 0, passage.blocks[tail - 1].kind == .photo else { failed = true; return false }
            passage.blocks[tail - 1].assets.append(file)
        } else {
            let photo = DiaryBlock(kind: .photo, assets: [file])
            tailID = passage.insert(photo, at: anchor, began: began)
            if tailID == nil { failed = true; return false }
        }
        return true
    }
}

enum AttachmentEdit {
    case move(Int)
    case movePhoto(UUID, Int)
    case separatePhotos
    case joinPrevious
    case insertText(after: Bool)
    case remove(UUID)
}

@MainActor
extension Passage {
    private mutating func beginIfNeeded(_ time: Date) {
        if beganAt == nil && !isEmpty { beganAt = time }
    }

    mutating func replaceText(_ text: DiaryBlock, replacing previous: DiaryBlock? = nil, at time: Date) {
        guard let index = blocks.firstIndex(where: { $0.id == text.id && $0.kind == text.kind }) else { return }
        // The view can deliver one last edit before SwiftUI reconciles a merge.
        if let previous, blocks[index].text != previous.text || blocks[index].styles != previous.styles { return }
        if text.supportsCaption {
            // A late keyboard callback must never restore moved or removed assets.
            blocks[index].text = text.text
            return
        }
        guard text.kind == .text else { return }
        blocks[index] = text
        beginIfNeeded(time)
    }

    /// A media insertion splits the selected run at the caret without flattening its styles.
    mutating func insert(_ item: DiaryBlock, at anchor: InsertionPoint, began time: Date) -> UUID? {
        guard anchor.passageID == id, !item.isEmpty, item.kind != .text,
              let index = blocks.firstIndex(where: { $0.id == anchor.blockID && $0.kind == .text })
        else { return nil }

        let original = blocks.remove(at: index)
        let content = JournalTypography.render(original)
        var split = min(content.length, max(0, anchor.offset))
        if split < content.length {
            let cluster = (content.string as NSString).rangeOfComposedCharacterSequence(at: split)
            if cluster.location < split { split = NSMaxRange(cluster) }
        }
        func text(_ start: Int, _ count: Int, id: UUID = UUID()) -> DiaryBlock {
            let fragment = content.attributedSubstring(from: NSRange(location: start, length: count))
            return DiaryBlock(id: id, text: fragment.string,
                              styles: original.hasFormatting ? JournalTypography.styles(fragment) : nil)
        }

        var position = index
        // A caption temporarily separates a batch from the next one. Keep its
        // empty insertion point so clearing the caption can rejoin the photos.
        // Adjacent photo blocks without this gap represent an explicit split.
        let afterCaption = item.kind == .photo && index > 0 && blocks[index - 1].kind == .photo
            && !blocks[index - 1].caption.isEmpty
        if split > 0 || afterCaption {
            blocks.insert(text(0, split, id: original.id), at: position)
            position += 1
        }
        if item.canGroupPhotos && position > 0 && blocks[position - 1].canGroupPhotos {
            blocks[position - 1].assets += item.assets
        } else {
            blocks.insert(item, at: position)
            position += 1
        }
        let tail = text(split, content.length - split)
        blocks.insert(tail, at: position)
        beginIfNeeded(time)
        return tail.id
    }

    func neighbor(of index: Int, direction: Int) -> Int? {
        guard direction == 1 || direction == -1 else { return nil }
        var candidate = index + direction
        while blocks.indices.contains(candidate) {
            let block = blocks[candidate]
            if block.kind != .text || !block.text.isEmpty { return candidate }
            candidate += direction
        }
        return nil
    }

    // Only coalesce the seam actually exposed by deleting or moving a separator.
    private mutating func joinPhotos(at index: Int) {
        guard index > 0, blocks.indices.contains(index),
              blocks[index - 1].canGroupPhotos, blocks[index].canGroupPhotos else { return }
        let next = blocks.remove(at: index)
        blocks[index - 1].assets += next.assets
    }

    /// The only optional return value is the text field that should receive the keyboard.
    mutating func changeAttachment(_ blockID: UUID, _ command: AttachmentEdit, focused: UUID? = nil) -> UUID? {
        guard let i = blocks.firstIndex(where: { $0.id == blockID && $0.kind != .text }) else { return nil }
        switch command {
        case .move(let direction):
            guard let target = neighbor(of: i, direction: direction) else { return nil }
            blocks.swapAt(i, target)
            if blocks[i].kind != blocks[target].kind {
                joinPhotos(at: max(i, target) + 1)
                joinPhotos(at: min(i, target))
            }
        case .movePhoto(let assetID, let direction):
            guard let source = blocks[i].assets.firstIndex(where: { $0.id == assetID }),
                  blocks[i].assets.indices.contains(source + direction) else { return nil }
            blocks[i].assets.swapAt(source, source + direction)
        case .separatePhotos:
            guard blocks[i].kind == .photo && blocks[i].assets.count > 1 else { return nil }
            // The caption stays below the last image, once, in its original position.
            let photos = blocks[i].assets.dropLast().map { DiaryBlock(kind: .photo, assets: [$0]) }
            blocks[i].assets.removeFirst(photos.count)
            blocks.insert(contentsOf: photos, at: i)
        case .joinPrevious:
            guard blocks[i].kind == .photo, let previous = neighbor(of: i, direction: -1),
                  blocks[previous].kind == .photo else { return nil }
            let restore = blocks[(previous + 1)..<i].contains { $0.id == focused }
            let other = blocks[i]
            blocks.removeSubrange((previous + 1)...i)
            blocks[previous].assets += other.assets
            blocks[previous].text = [blocks[previous].caption, other.caption]
                .filter { !$0.isEmpty }.joined(separator: "\n")
            if restore {
                let group = blocks[previous].id
                return changeAttachment(group, .insertText(after: true))
            }
        case .insertText(let after):
            let next = after ? i + 1 : i - 1
            if blocks.indices.contains(next) && blocks[next].kind == .text { return blocks[next].id }
            let body = DiaryBlock()
            blocks.insert(body, at: after ? i + 1 : i)
            return body.id
        case .remove(let assetID):
            blocks[i].assets.removeAll { $0.id == assetID }
            guard blocks[i].assets.isEmpty else { return nil }
            let removed = blocks.remove(at: i)
            if removed.kind != .photo { joinPhotos(at: i) }
            if blocks.isEmpty {
                blocks = [DiaryBlock()]
                return blocks.first?.id
            }
            if i > 0 && i < blocks.count && blocks[i - 1].kind == .text && blocks[i].kind == .text {
                let following = blocks.remove(at: i)
                if blocks[i - 1].hasFormatting || following.hasFormatting {
                    let merged = NSMutableAttributedString(attributedString: JournalTypography.render(blocks[i - 1]))
                    merged.append(JournalTypography.render(following))
                    blocks[i - 1].styles = JournalTypography.styles(merged)
                    blocks[i - 1].legacyRTF = nil
                }
                blocks[i - 1].text += following.text
                return blocks[i - 1].id
            }
        }
        return nil
    }
}
