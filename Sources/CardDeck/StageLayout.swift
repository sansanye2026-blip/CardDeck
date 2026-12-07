import AppKit

struct StageLayout {
    let workspace: CGRect
    let bar: CGRect
    let stage: CGRect
    let left: CGRect
    let right: CGRect?
    let divider: CGRect?

    static let railGap: CGFloat = 10
    static let splitGap: CGFloat = 10
    static let compactRailWidth: CGFloat = 68
    static let expandedRailWidth: CGFloat = 224
    static let topRailHeight: CGFloat = 62

    init(workspace: CGRect, position: RailPosition, narrow: Bool, split: Bool, ratio: Double, navigationExtent: CGFloat? = nil, railPreferredHeight: CGFloat? = nil) {
        self.workspace = workspace
        let thickness: CGFloat = navigationExtent ?? (position == .top ? Self.topRailHeight : (narrow ? Self.compactRailWidth : Self.expandedRailWidth))
        switch position {
        case .top:
            let (railRect, rest) = workspace.divided(atDistance: thickness, from: .maxYEdge)
            bar = railRect
            stage = CGRect(x: rest.minX, y: rest.minY, width: rest.width, height: max(200, rest.height - Self.railGap))
        case .left:
            let (railRect, rest) = workspace.divided(atDistance: thickness, from: .minXEdge)
            if let preferred = railPreferredHeight {
                let h = min(railRect.height, max(240, preferred)).rounded()
                let y = (railRect.midY - h / 2).rounded()
                bar = CGRect(x: railRect.minX, y: y, width: railRect.width, height: h)
            } else {
                bar = railRect
            }
            stage = CGRect(x: rest.minX + Self.railGap, y: rest.minY, width: max(280, rest.width - Self.railGap), height: rest.height)
        case .right:
            let (railRect, rest) = workspace.divided(atDistance: thickness, from: .maxXEdge)
            if let preferred = railPreferredHeight {
                let h = min(railRect.height, max(240, preferred)).rounded()
                let y = (railRect.midY - h / 2).rounded()
                bar = CGRect(x: railRect.minX, y: y, width: railRect.width, height: h)
            } else {
                bar = railRect
            }
            stage = CGRect(x: rest.minX, y: rest.minY, width: max(280, rest.width - Self.railGap), height: rest.height)
        }
        if split {
            let clamped = min(0.7, max(0.3, ratio))
            let width = floor((stage.width - Self.splitGap) * clamped)
            left = CGRect(x: stage.minX, y: stage.minY, width: width, height: stage.height)
            divider = CGRect(x: left.maxX, y: stage.minY, width: Self.splitGap, height: stage.height)
            right = CGRect(x: left.maxX + Self.splitGap, y: stage.minY, width: stage.width - Self.splitGap - width, height: stage.height)
        } else {
            left = stage
            right = nil
            divider = nil
        }
    }

    init(workspace: CGRect, top: Bool, narrow: Bool, split: Bool, ratio: Double, navigationExtent: CGFloat? = nil) {
        self.init(workspace: workspace, position: top ? .top : .left, narrow: narrow, split: split, ratio: ratio, navigationExtent: navigationExtent)
    }

    func following(_ frame: CGRect, rightHand: Bool, ratio: Double) -> CGRect {
        let slot = rightHand ? (right ?? left) : left
        let sameWidth = abs(slot.width - frame.width) <= 1
        let sameHeight = abs(slot.height - frame.height) <= 1
        if sameWidth && sameHeight {
            return workspace.offsetBy(dx: frame.minX - slot.minX, dy: frame.minY - slot.minY)
        }
        let share = right == nil ? 1 : rightHand ? 1 - ratio : ratio
        let contentWidth = sameWidth ? stage.width : (frame.width / share).rounded() + (right == nil ? 0 : Self.splitGap)
        let leading = stage.minX - workspace.minX
        let trailing = workspace.maxX - stage.maxX
        let height = (sameHeight ? stage.height : frame.height) + workspace.height - stage.height
        let x = rightHand ? frame.maxX - contentWidth - leading : frame.minX - leading
        return CGRect(x: x, y: frame.minY, width: contentWidth + leading + trailing, height: height)
    }

    func accommodating(leftMinimum: CGSize, rightMinimum: CGSize, ratio: Double, screen: CGRect) -> (CGRect, Double) {
        let side = workspace.width - stage.width
        let chrome = workspace.height - stage.height
        let split = right != nil
        let usable = split ? stage.width - Self.splitGap : stage.width
        let minUsable: CGFloat = split ? max(leftMinimum.width + rightMinimum.width,
            ceil(leftMinimum.width / 0.7), ceil(rightMinimum.width / 0.7)) : leftMinimum.width
        let required = max(usable, minUsable) + (split ? Self.splitGap : 0) + side
        let width = min(screen.width, required)
        let height = min(screen.height, max(workspace.height, max(leftMinimum.height, rightMinimum.height) + chrome))
        let bounds = Self.fit(CGRect(x: workspace.minX, y: workspace.maxY - height, width: width, height: height), in: screen)
        guard split else { return (bounds, ratio) }
        let total = max(1, bounds.width - side - Self.splitGap)
        let low = max(0.3, leftMinimum.width / total)
        let high = min(0.7, 1 - rightMinimum.width / total)
        return (bounds, low <= high ? min(high, max(low, ratio)) : ratio)
    }

    static func fit(_ rect: CGRect, in screen: CGRect) -> CGRect {
        let width = min(screen.width, max(560, rect.width))
        let height = min(screen.height, max(380, rect.height))
        return CGRect(x: min(max(screen.minX, rect.minX), screen.maxX - width),
                      y: min(max(screen.minY, rect.minY), screen.maxY - height),
                      width: width, height: height)
    }
}

enum CardSearch {
    static func rank(_ term: String, name: String, group: String) -> Int? {
        func normalize(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
                .lowercased().filter { !$0.isWhitespace }
        }
        let query = normalize(term)
        let title = normalize(name)
        if query.isEmpty { return 0 }
        if title == query { return 0 }
        if title.hasPrefix(query) { return 1 }
        let initials = name.split { !$0.isLetter && !$0.isNumber }.compactMap(\.first)
        if normalize(String(initials)).hasPrefix(query) { return 2 }
        if title.contains(query) { return 3 }
        var rest = title[...]
        for letter in query {
            guard let index = rest.firstIndex(of: letter) else {
                return normalize(group).contains(query) ? 1000 : nil
            }
            rest = rest[rest.index(after: index)...]
        }
        return 4 + title.distance(from: title.startIndex, to: rest.startIndex)
    }
}
