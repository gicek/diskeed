import DiskeedCore
import SwiftUI

/// A map of nested tiles with areas in proportion to their size. Made of views, because Canvas reserves about 80 MB of graphics memory.
struct TreemapView: View {
    struct Tile: Equatable {
        let item: SpaceItem?; let rect: CGRect; let depth: Int; let color: Color; let top: String; let labelled: Bool
        /// A folder appears once per level.
        var id: String { "\(depth)/\(item?.path ?? top)" }
    }
    let items: [SpaceItem], nested: [String: [SpaceItem]], hues: [String: Int]
    @Binding var selection: String?
    @Binding var hovered: SpaceItem?
    let open: (SpaceItem) -> Void
    var body: some View {
        GeometryReader { g in
            let tiles = layout(g.size)
            let hit = { (p: CGPoint) in tiles.last { $0.item != nil && $0.rect.contains(p) } }
            ZStack(alignment: .topLeading) {
                // Pointing at a tile changes only the highlight, so the other tiles are not updated.
                TileLayer(tiles: tiles).equatable()
                ForEach(tiles.filter(isHighlighted), id: \.id) { t in
                    let picked = t.depth == 0 && t.item?.path == selection
                    t.shape.fill(t.color.opacity(t.item?.path == hovered?.path ? 0.16 : 0))
                        .overlay { t.shape.strokeBorder(t.color, lineWidth: picked ? 2.5 : 1.5) }
                        .frame(width: t.rect.width, height: t.rect.height).offset(x: t.rect.minX, y: t.rect.minY)
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            .contentShape(.rect)
            .onContinuousHover { p in
                var item: SpaceItem?
                if case .active(let pt) = p { item = hit(pt)?.item }
                if item != hovered { hovered = item }
            }
            .gesture(
                SpatialTapGesture(count: 2).onEnded { v in if let i = hit(v.location)?.item { open(i) } }
                    .exclusively(before: SpatialTapGesture().onEnded { v in selection = hit(v.location)?.top }))
        }
        .accessibilityHint("Click to select, double-click to open")
        .accessibilityLabel("Map of used space. The list has the details.")
    }

    private func layout(_ size: CGSize) -> [Tile] {
        var out: [Tile] = []
        func place(_ list: [SpaceItem], _ total: Int64?, _ area: CGRect, _ depth: Int, _ color: Color?, _ top: String?) {
            var entries: [(SpaceItem?, Double)] = list.filter { $0.allocated > 0 }.prefix(60).map { ($0, Double($0.allocated)) }
            // Files that are not listed share one tile, so that the areas stay proportional.
            if let total { let rest = Double(total) - entries.reduce(0) { $0 + $1.1 }; if rest > 0 { entries.append((nil, rest)) } }
            entries.sort { $0.1 > $1.1 }
            for (e, raw) in zip(entries, Treemap.squarify(entries.map(\.1), area)) {
                let r = raw.insetBy(dx: depth == 0 ? 2 : 1, dy: depth == 0 ? 2 : 1)
                guard r.width > 2, r.height > 2 else { continue }
                let c = color ?? e.0.flatMap { hues[$0.path] }.map { Color.categorical[$0] } ?? .gray
                let key = top ?? e.0?.path ?? ""
                let label = r.width > 48 && r.height > 22
                out.append(Tile(item: e.0, rect: r, depth: depth, color: c, top: key, labelled: label))
                if depth < 2, let i = e.0, let sub = nested[i.path], !sub.isEmpty, r.width > 64, r.height > 58 {
                    place(
                        sub, i.allocated, CGRect(x: r.minX + 4, y: r.minY + 24, width: r.width - 8, height: r.height - 28), depth + 1, c,
                        key)
                }
            }
        }
        place(items, nil, CGRect(origin: .zero, size: size), 0, nil, nil)
        return out
    }

    private func isHighlighted(_ t: Tile) -> Bool {
        guard let path = t.item?.path else { return false }
        return path == hovered?.path || t.depth == 0 && path == selection
    }
}

extension TreemapView.Tile {
    fileprivate var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: min([10, 7, 5][depth], rect.width / 4, rect.height / 4), style: .continuous)
    }
}

private struct TileLayer: View, Equatable {
    let tiles: [TreemapView.Tile]
    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(tiles.enumerated()), id: \.offset) { _, t in
                t.shape.fill(t.color.opacity(t.depth == 0 ? 0.26 : 0.22))
                    .overlay(alignment: .topLeading) { if t.labelled, let i = t.item { label(t, i) } }
                    .frame(width: t.rect.width, height: t.rect.height).offset(x: t.rect.minX, y: t.rect.minY)
            }
        }
    }

    /// Without enough room, shows only the name and truncates it.
    private func label(_ t: TreemapView.Tile, _ i: SpaceItem) -> some View {
        HStack(spacing: 8) {
            Text(i.name).font(t.depth == 0 ? .callout.weight(.semibold) : .caption).lineLimit(1)
            Spacer(minLength: 0)
            if t.rect.width > 145 { Text(Fmt.bytes(i.allocated)).font(.caption).foregroundStyle(.secondary).fixedSize() }
        }
        .padding(.horizontal, 7).frame(width: t.rect.width, height: 17).padding(.top, 4)
    }
}
