import CoreGraphics
import Foundation

enum SplitDirection: String, Codable {
    case horizontal
    case vertical

    /// The axis Split Automatically picks for a pane `size` on screen: its
    /// longer one (Ghostty's `new_split`), so a wide pane splits left/right
    /// and a tall one top/bottom. A never-shown pane measures zero and splits
    /// left/right.
    static func auto(for size: CGSize) -> SplitDirection {
        size.height > size.width ? .vertical : .horizontal
    }
}

/// Which side of a split a node occupies along the branch's axis: `.first` is
/// the leading edge (left of a horizontal split, top of a vertical one),
/// `.second` the trailing edge.
enum SplitPosition { case first, second }

/// Which edge of a pane a dragged pane is dropped onto. Determines how the
/// destination is split and on which side the dragged pane lands.
enum PaneDropZone: Equatable {
    case left
    case right
    case top
    case bottom

    /// The drop zone for a cursor position inside a pane: the four triangular
    /// regions formed by the pane's diagonals, i.e. whichever edge is closest.
    static func calculate(at point: CGPoint, in size: CGSize) -> PaneDropZone {
        guard size.width > 0, size.height > 0 else { return .right }
        let distToLeft = point.x / size.width
        let distToRight = 1 - distToLeft
        let distToTop = point.y / size.height
        let distToBottom = 1 - distToTop
        let minDist = min(distToLeft, distToRight, distToTop, distToBottom)
        if minDist == distToLeft { return .left }
        if minDist == distToRight { return .right }
        if minDist == distToTop { return .top }
        return .bottom
    }

    var splitDirection: SplitDirection {
        switch self {
        case .left,
             .right: .horizontal
        case .top,
             .bottom: .vertical
        }
    }

    var splitPosition: SplitPosition {
        switch self {
        case .left,
             .top: .first
        case .right,
             .bottom: .second
        }
    }
}

/// Recursive split tree. Each leaf is a `Pane`, each branch splits two subtrees.
enum SplitNode: Identifiable {
    case pane(Pane)
    indirect case split(SplitBranch)

    var id: UUID {
        switch self {
        case let .pane(p): p.id
        case let .split(b): b.id
        }
    }
}

// MARK: - Reads of the tree

@MainActor
extension SplitNode {
    func contains(paneID: UUID) -> Bool {
        switch self {
        case let .pane(p): p.id == paneID
        case let .split(b): b.first.contains(paneID: paneID) || b.second.contains(paneID: paneID)
        }
    }

    func allPanes() -> [Pane] {
        switch self {
        case let .pane(p): [p]
        case let .split(b): b.first.allPanes() + b.second.allPanes()
        }
    }

    /// What a window draws of this tree: the zoomed pane alone, else the
    /// whole tree. The tab's previews draw the same (issue 1219), because a
    /// zoomed pane has the size of the whole area.
    func shown(zoomedPaneID: UUID?) -> SplitNode {
        if let zoomedPaneID, let pane = findPane(id: zoomedPaneID) { return .pane(pane) }
        return self
    }

    func findPane(id: UUID) -> Pane? {
        switch self {
        case let .pane(p): p.id == id ? p : nil
        case let .split(b): b.first.findPane(id: id) ?? b.second.findPane(id: id)
        }
    }

    func paneFrames(in rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> [UUID: CGRect] {
        switch self {
        case let .pane(p):
            return [p.id: rect]
        case let .split(b):
            let r = min(max(b.ratio, 0), 1)
            if b.direction == .horizontal {
                let w1 = rect.width * r
                let r1 = CGRect(x: rect.minX, y: rect.minY, width: w1, height: rect.height)
                let r2 = CGRect(x: rect.minX + w1, y: rect.minY, width: rect.width - w1, height: rect.height)
                return b.first.paneFrames(in: r1).merging(b.second.paneFrames(in: r2)) { a, _ in a }
            }
            let h1 = rect.height * r
            let r1 = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: h1)
            let r2 = CGRect(x: rect.minX, y: rect.minY + h1, width: rect.width, height: rect.height - h1)
            return b.first.paneFrames(in: r1).merging(b.second.paneFrames(in: r2)) { a, _ in a }
        }
    }

    /// Find the nearest pane in a direction from the currently focused pane.
    /// Panes at the same distance resolve in tree order (the first one wins),
    /// so the answer never depends on dictionary order. Move Pane swaps with
    /// this pane and must pick the same one each time.
    func nearestPane(from focusedID: UUID, direction: PaneFocusDirection) -> UUID? {
        let frames = paneFrames()
        guard let focusedFrame = frames[focusedID] else { return nil }
        var bestID: UUID?
        var bestDist: CGFloat = .greatestFiniteMagnitude
        for id in allPanes().map(\.id) where id != focusedID {
            guard let frame = frames[id] else { continue }
            let isCandidate: Bool = switch direction {
            case .left: frame.midX < focusedFrame.midX && frame.maxY > focusedFrame.minY && frame.minY < focusedFrame.maxY
            case .right: frame.midX > focusedFrame.midX && frame.maxY > focusedFrame.minY && frame.minY < focusedFrame.maxY
            case .up: frame.midY < focusedFrame.midY && frame.maxX > focusedFrame.minX && frame.minX < focusedFrame.maxX
            case .down: frame.midY > focusedFrame.midY && frame.maxX > focusedFrame.minX && frame.minX < focusedFrame.maxX
            }
            guard isCandidate else { continue }
            let dist: CGFloat = switch direction {
            case .left,
                 .right: abs(focusedFrame.midX - frame.midX)
            case .up,
                 .down: abs(focusedFrame.midY - frame.midY)
            }
            if dist < bestDist { bestDist = dist
                bestID = id
            }
        }
        return bestID
    }
}

enum PaneFocusDirection { case left, right, up, down }

@MainActor
extension SplitNode {
    /// Number of "cells" this subtree contributes when laid out along the given
    /// direction. Same-direction descendants expand to their leaf count;
    /// different-direction or leaf nodes count as a single cell. Also feeds
    /// `TabDropPlacer`'s preview widths (#227).
    func tileUnits(along direction: SplitDirection) -> Int {
        switch self {
        case .pane: 1
        case let .split(b):
            b.direction == direction
                ? b.first.tileUnits(along: direction) + b.second.tileUnits(along: direction)
                : 1
        }
    }

    /// The ratio that a keyboard resize gives the nearest split of the
    /// direction's axis around the pane: its id and its new ratio, clamped to
    /// 0.15…0.85. nil when the pane is in no split of that axis. The server
    /// sets it (`split.ratio`): the app keeps no code that changes a tree.
    func resizedRatio(paneID: UUID, direction: PaneFocusDirection, delta: CGFloat) -> (UUID, CGFloat)? {
        let axis: SplitDirection = (direction == .left || direction == .right) ? .horizontal : .vertical
        let sign: CGFloat = (direction == .right || direction == .down) ? 1 : -1
        guard let branch = nearestBranch(of: paneID, axis: axis) else { return nil }
        return (branch.id, min(max(branch.ratio + sign * delta, 0.15), 0.85))
    }

    /// The closest split of `axis` that holds the pane (control CLI
    /// `pane resize-split`, the keyboard resize). nil when no such split
    /// exists.
    func nearestBranch(of paneID: UUID, axis: SplitDirection) -> SplitBranch? {
        guard case let .split(branch) = self, contains(paneID: paneID) else { return nil }
        // A deeper (closer) split wins.
        if let deeper = branch.first.nearestBranch(of: paneID, axis: axis) ?? branch.second.nearestBranch(of: paneID, axis: axis) {
            return deeper
        }
        return branch.direction == axis ? branch : nil
    }
}
