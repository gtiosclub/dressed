import SwiftUI

/// Covers the avatar while an outfit renders, in the order the user sees it:
/// 1. wardrobe: closet pieces spin past in rows and settle on the chosen look,
/// 2. merge: the chosen pieces drift together and blur into a pixelated figure
///    (the finished outfit when `result` is already known, otherwise the current avatar),
/// 3. pairing: if the render is still running, the figure stays as coarse pixels linked by drifting nodes,
/// 4. reveal: once `result` is set and the merge is over, the new image sharpens out of the pixels.
/// Reduce Motion shows the chosen pieces and a caption only. It never takes touches.
struct TryOnGeneratingOverlay: View {
    /// Closet pieces to spin through. Empty skips straight to pairing, as when creating the avatar.
    var closet: [ClothingItem] = []
    /// The pieces being put on.
    var look: [ClothingItem] = []
    var image: (ClothingItem) -> Image = { _ in Image("TablerPhoto") }
    /// What the avatar looks like now, pixelated while waiting.
    var figure: UIImage?
    /// The finished render. Setting it starts the reveal.
    var result: UIImage?
    /// Where the figure is drawn, so the reveal lands exactly on the avatar underneath.
    var figureSize: @MainActor (CGSize) -> CGSize = { $0 }
    var title: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    @State private var revealStart: Date?
    @State private var pixels: [UIImage] = []
    @State private var resultPixels: [UIImage] = []

    static let wardrobeDuration: Double = 3.9
    static let mergeDuration: Double = 1.5
    /// The reveal never starts before this, so the spin and merge always play in full.
    static let introDuration: Double = wardrobeDuration + mergeDuration
    static let revealDuration: Double = 1.35
    /// How long the sharp result stays before the overlay is removed.
    static let holdDuration: Double = 0.75
    /// Start to finish for an outfit whose render is already cached (7.5 s).
    static let cachedPlaybackDuration: Double = introDuration + revealDuration + holdDuration
    /// Where the merging pieces gather, as a fraction of the screen height.
    private static let mergeCenter: CGFloat = 0.49
    /// Pixel columns, coarse to fine.
    private static let blockLevels = [24, 36, 52, 80, 128]
    private static let statuses = ["Pairing the pieces", "Fitting to your shape", "Finishing the details"]

    private var showsWardrobe: Bool { !closet.isEmpty && !look.isEmpty }

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let elapsed = timeline.date.timeIntervalSince(start)
            let reveal = revealStart.flatMap { revealAt -> Double? in
                let since = timeline.date.timeIntervalSince(revealAt)
                return since >= 0 ? min(since / Self.revealDuration, 1) : nil
            }
            let wardrobeLeft = showsWardrobe ? Self.wardrobeDuration - elapsed : 0
            let mergeElapsed = elapsed - Self.wardrobeDuration
            let merging = showsWardrobe && wardrobeLeft <= 0 && mergeElapsed < Self.mergeDuration

            GeometryReader { geo in
                ZStack {
                    aurora(time: reduceMotion ? 0 : elapsed)
                    if reduceMotion {
                        stillLook
                    } else if let reveal {
                        revealFigure(progress: reveal, size: figureSize(geo.size))
                    } else if wardrobeLeft > 0 {
                        wardrobe(elapsed: elapsed, size: geo.size)
                    } else if merging {
                        merge(progress: mergeElapsed / Self.mergeDuration, size: geo.size)
                    } else {
                        let since = elapsed - (showsWardrobe ? Self.introDuration : 0)
                        // After a merge the pixelated figure is already showing, so it does not fade in again.
                        pairing(elapsed: since, size: geo.size)
                            .opacity(showsWardrobe ? 1 : min(since / 0.5, 1))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .overlay(alignment: .bottom) {
                    if reveal != nil {
                        footer("Your look is ready", showsPieces: true)
                    } else if reduceMotion || wardrobeLeft > 0 || merging {
                        footer(title ?? (elapsed < 1.3 ? "Looking through your wardrobe…" : "Putting your look together…"))
                    } else if let title {
                        footer(title)
                    }
                }
            }
        }
        .background(DSColor.background.ignoresSafeArea())
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(result == nil ? title ?? "Generating your look. This can take a minute." : "Your look is ready")
        .accessibilityIdentifier("tryon.generating")
        .onAppear {
            start = Date()
            pixels = Self.pixelated(figure)
            AccessibilityNotification.Announcement(title ?? "Generating your look").post()
        }
        .onChange(of: figure) { _, new in
            pixels = Self.pixelated(new)
        }
        .onChange(of: result) { _, new in
            resultPixels = Self.pixelated(new)
            let earliest = start.addingTimeInterval(showsWardrobe ? Self.introDuration : 0)
            revealStart = new == nil ? nil : max(Date(), earliest)
            if new != nil { AccessibilityNotification.Announcement("Your look is ready").post() }
        }
    }

    // MARK: - Backdrop

    /// Soft colour clouds drifting over white, with a faint sparkle grid.
    private func aurora(time: Double) -> some View {
        let drift = Float(sin(time * 0.7)) * 0.12
        let sway = Float(cos(time * 0.5)) * 0.1
        return ZStack {
            MeshGradient(
                width: 3,
                height: 4,
                points: [
                    [0, 0], [0.5, 0], [1, 0],
                    [0, 0.34], [0.5 + drift, 0.3 + sway], [1, 0.3],
                    [0, 0.64], [0.5 - drift, 0.62 - sway], [1, 0.66],
                    [0, 1], [0.5, 1], [1, 1]
                ],
                colors: [
                    DSColor.background, DSColor.background, DSColor.background,
                    DSColor.auroraSky, DSColor.auroraPeach, DSColor.auroraLilac,
                    DSColor.auroraBlue, DSColor.auroraLilac, DSColor.auroraSky,
                    DSColor.background, DSColor.auroraPeach, DSColor.background
                ]
            )
            Canvas { context, size in
                let area = CGRect(x: 0, y: size.height * 0.28, width: size.width, height: size.height * 0.42)
                let step: CGFloat = 44
                var column = 0
                for x in stride(from: step / 2, through: area.maxX, by: step) {
                    var row = 0
                    for y in stride(from: area.minY, through: area.maxY, by: step) {
                        let fade = 1 - abs(y - area.midY) / (area.height / 2)
                        context.fill(
                            Path(CGRect(x: x, y: y, width: step, height: 0.5)),
                            with: .color(.white.opacity(0.5 * fade))
                        )
                        context.fill(
                            Path(CGRect(x: x, y: y, width: 0.5, height: step)),
                            with: .color(.white.opacity(0.5 * fade))
                        )
                        let twinkle = max(0, sin(time * 2.4 + Double(column * 7 + row * 3)))
                        context.fill(
                            Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)),
                            with: .color(.white.opacity(twinkle * fade))
                        )
                        row += 1
                    }
                    column += 1
                }
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - Wardrobe

    private struct Lane {
        let categories: [ClothingCategory]
        /// Vertical centre and item height, as fractions of the screen height.
        let center: CGFloat
        let height: CGFloat
        /// When this row stops spinning.
        let settle: Double
        /// Pieces that go past before it stops.
        let travel: Double
    }

    private static let lanes = [
        Lane(categories: [.tops, .outerwear, .other], center: 0.27, height: 0.22, settle: 1.6, travel: 9),
        Lane(categories: [.pants, .skirts, .dresses], center: 0.50, height: 0.27, settle: 1.9, travel: 11),
        Lane(categories: [.shoes], center: 0.71, height: 0.09, settle: 2.2, travel: 13)
    ]

    private func wardrobe(elapsed: Double, size: CGSize) -> some View {
        ZStack {
            ForEach(Self.lanes.indices, id: \.self) { index in
                row(Self.lanes[index], elapsed: elapsed, size: size)
            }
        }
    }

    @ViewBuilder
    private func row(_ lane: Lane, elapsed: Double, size: CGSize) -> some View {
        let pieces = closet.filter { lane.categories.contains($0.category) }
        if !pieces.isEmpty {
            let chosen = pieces.firstIndex { piece in look.contains { $0.id == piece.id } }
            let progress = min(elapsed / lane.settle, 1)
            let remaining = pow(1 - progress, 3)
            let position = Double(chosen ?? 0) - lane.travel * remaining
            let speed = 1 - progress
            // Rows without a chosen piece (a dress covers the top) fade away as they stop.
            let rowOpacity = chosen == nil ? 1 - progress : 1
            let first = Int(position.rounded(.down)) - 2

            ForEach(first...(first + 5), id: \.self) { slot in
                let distance = Double(slot) - position
                let side = min(abs(distance), 1)
                // Neighbours stay while spinning, then step back so the look stands out.
                let neighbourOpacity = 1 - side * (0.35 + 0.65 * progress)
                // A short closet repeats; once settled each piece shows only once.
                let piece = pieces[((slot % pieces.count) + pieces.count) % pieces.count]
                image(piece)
                    .resizable()
                    .scaledToFit()
                    .blendMode(.multiply)
                    .frame(width: size.width * 0.4, height: size.height * lane.height)
                    .blur(radius: speed * 5 + side * 2.5)
                    .scaleEffect(1 - side * 0.12)
                    .opacity(max(neighbourOpacity, 0) * rowOpacity)
                    .position(
                        x: size.width / 2 + CGFloat(distance) * size.width * 0.38,
                        y: size.height * lane.center
                    )
            }
        }
    }

    // MARK: - Merge

    /// The settled pieces drift together, shrink and blur away as the coarse figure fades in under them.
    private func merge(progress: Double, size: CGSize) -> some View {
        let eased = progress * progress * (3 - 2 * progress)
        let source = resultPixels.isEmpty ? pixels : resultPixels
        return ZStack {
            if let coarsest = source.first {
                figureImage(coarsest, size: figureSize(size))
                    .opacity(eased)
            }
            // The figure can be wider than the screen; the pieces get their own screen-sized layer,
            // so their positions line up with the wardrobe rows they come from.
            ZStack {
                ForEach(Self.lanes.indices, id: \.self) { index in
                    let lane = Self.lanes[index]
                    if let piece = chosenPiece(in: lane) {
                        image(piece)
                            .resizable()
                            .scaledToFit()
                            .blendMode(.multiply)
                            .frame(width: size.width * 0.4, height: size.height * lane.height)
                            .scaleEffect(1 - 0.3 * eased)
                            .blur(radius: 10 * eased)
                            .opacity(1 - eased)
                            .position(
                                x: size.width / 2,
                                y: size.height * (lane.center + (Self.mergeCenter - lane.center) * eased * 0.7)
                            )
                    }
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }

    /// The piece a wardrobe row settles on, matching `row`.
    private func chosenPiece(in lane: Lane) -> ClothingItem? {
        closet
            .filter { lane.categories.contains($0.category) }
            .first { piece in look.contains { $0.id == piece.id } }
    }

    // MARK: - Pairing

    /// Node positions as fractions of the screen; the first carries the status label.
    private static let nodes: [CGPoint] = [
        CGPoint(x: 0.2, y: 0.55), CGPoint(x: 0.72, y: 0.31), CGPoint(x: 0.79, y: 0.5),
        CGPoint(x: 0.46, y: 0.68), CGPoint(x: 0.28, y: 0.27)
    ]
    private static let links = [(0, 1), (1, 2), (0, 3), (3, 2), (4, 1), (4, 0)]

    private func pairing(elapsed: Double, size: CGSize) -> some View {
        // Steps between the coarse levels so the picture keeps resolving without ever finishing.
        let steps = [0, 1, 2, 1, 0, 1, 2, 3, 2, 1]
        // Glides between the keyframes instead of snapping, so the blocks dissolve into each other.
        let beat = elapsed / 0.9
        let whole = Int(beat)
        let fraction = Self.smooth(beat - Double(whole))
        let from = steps[whole % steps.count]
        let to = steps[(whole + 1) % steps.count]
        let status = title == nil ? Self.statuses[Int(elapsed / 6) % Self.statuses.count] : nil

        return ZStack {
            if pixels.indices.contains(from), pixels.indices.contains(to) {
                crossfadedFigure(pixels[from], pixels[to], mix: from == to ? 0 : fraction, size: figureSize(size))
            }
            constellation(elapsed: elapsed, status: status)
        }
    }

    private func constellation(elapsed: Double, status: String?) -> some View {
        GeometryReader { geo in
            let points = Self.nodes.enumerated().map { index, node in
                CGPoint(
                    x: node.x * geo.size.width + CGFloat(sin(elapsed * 0.9 + Double(index) * 2)) * 10,
                    y: node.y * geo.size.height + CGFloat(cos(elapsed * 0.7 + Double(index))) * 12
                )
            }
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    for (from, to) in Self.links {
                        var line = Path()
                        line.move(to: points[from])
                        line.addLine(to: points[to])
                        context.stroke(line, with: .color(DSColor.brand.opacity(0.45)), lineWidth: 1)
                        // A spark running along each link.
                        let along = (elapsed * 0.45 + Double(from + to) * 0.23).truncatingRemainder(dividingBy: 1)
                        let spark = CGPoint(
                            x: points[from].x + (points[to].x - points[from].x) * along,
                            y: points[from].y + (points[to].y - points[from].y) * along
                        )
                        context.fill(
                            Path(ellipseIn: CGRect(x: spark.x - 2.5, y: spark.y - 2.5, width: 5, height: 5)),
                            with: .color(.white)
                        )
                    }
                    for point in points {
                        let square = CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)
                        context.fill(Path(square), with: .color(.white))
                        context.stroke(Path(square), with: .color(DSColor.brand), lineWidth: 1.5)
                    }
                    // Glass tiles that jump around the figure.
                    let tileBeat = elapsed / 1.4
                    let beat = Int(tileBeat)
                    // Each tile fades in and out where it lands rather than popping.
                    let tileOpacity = sin(.pi * (tileBeat - Double(beat)))
                    for tile in 0..<3 {
                        let seed = beat * 31 + tile * 17
                        let rect = CGRect(
                            x: size.width * (0.22 + CGFloat(seed * 13 % 50) / 100),
                            y: size.height * (0.2 + CGFloat(seed * 7 % 52) / 100),
                            width: CGFloat(24 + seed % 30),
                            height: CGFloat(24 + seed % 30)
                        )
                        context.fill(Path(rect), with: .color(.white.opacity(0.28 * tileOpacity)))
                        context.stroke(Path(rect), with: .color(.white.opacity(0.8 * tileOpacity)), lineWidth: 0.5)
                    }
                }
                if let status {
                    statusCapsule(status)
                        .offset(x: points[0].x + 14, y: points[0].y - 16)
                        .id(status)
                        .transition(.opacity)
                }
            }
        }
    }

    // MARK: - Reveal

    private func revealFigure(progress: Double, size: CGSize) -> some View {
        let frames = resultPixels + [result].compactMap { $0 }
        // Eased position along the coarse-to-sharp frames, with the neighbouring two blended.
        let position = Self.smooth(progress) * Double(max(frames.count - 1, 0))
        let lower = min(Int(position), max(frames.count - 1, 0))
        let upper = min(lower + 1, frames.count - 1)
        return ZStack {
            if frames.indices.contains(lower) {
                crossfadedFigure(frames[lower], frames[upper], mix: position - Double(lower), size: size)
            }
        }
    }

    private static func smooth(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Two block levels dissolved into each other, then multiplied onto the backdrop as one picture.
    private func crossfadedFigure(_ base: UIImage, _ top: UIImage, mix: Double, size: CGSize) -> some View {
        ZStack {
            plainFigure(base, size: size)
            plainFigure(top, size: size).opacity(mix)
        }
        .compositingGroup()
        .blendMode(.multiply)
    }

    private func plainFigure(_ image: UIImage, size: CGSize) -> some View {
        Image(uiImage: image)
            .interpolation(.none)
            .resizable()
            .frame(width: size.width, height: size.height)
    }

    private func figureImage(_ image: UIImage, size: CGSize) -> some View {
        Image(uiImage: image)
            .interpolation(.none)
            .resizable()
            .frame(width: size.width, height: size.height)
            // The render's white backdrop lets the colours through.
            .blendMode(.multiply)
    }

    /// The image redrawn at each block level; scaled back up without smoothing it reads as pixels.
    private static func pixelated(_ image: UIImage?) -> [UIImage] {
        guard let image, image.size.width > 0 else { return [] }
        return blockLevels.map { columns in
            let size = CGSize(width: CGFloat(columns), height: CGFloat(columns) * image.size.height / image.size.width)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
        }
    }

    // MARK: - Captions

    private var stillLook: some View {
        VStack(spacing: DSSpacing.md) {
            ForEach(look.prefix(3)) { piece in
                image(piece)
                    .resizable()
                    .scaledToFit()
                    .blendMode(.multiply)
                    .frame(maxWidth: 160, maxHeight: 160)
            }
        }
    }

    private func footer(_ text: String, showsPieces: Bool = false) -> some View {
        VStack(spacing: DSSpacing.md) {
            if showsPieces, !look.isEmpty {
                HStack(spacing: DSSpacing.sm) {
                    ForEach(look.prefix(4)) { piece in
                        image(piece).resizable().scaledToFit().frame(width: 30, height: 30)
                    }
                }
                .padding(.horizontal, DSSpacing.md)
                .padding(.vertical, DSSpacing.sm)
                .background(DSColor.glass, in: Capsule())
            }
            Text(text)
                .font(DSFont.button)
                .foregroundStyle(DSColor.textStrong)
                .padding(.horizontal, DSSpacing.lg)
                .padding(.vertical, DSSpacing.sm)
                .background(DSColor.glass, in: Capsule())
        }
        // Clears the undo and share buttons.
        .padding(.bottom, 64)
    }

    private func statusCapsule(_ text: String) -> some View {
        Text(text)
            .font(DSFont.button)
            .foregroundStyle(DSColor.textStrong)
            .padding(.horizontal, DSSpacing.md)
            .padding(.vertical, DSSpacing.sm)
            .background(DSColor.glass, in: Capsule())
            .fixedSize()
    }
}

#Preview {
    TryOnGeneratingOverlay(
        closet: ClothingItem.previewSamples,
        look: Array(ClothingItem.previewSamples.prefix(3)),
        figure: UIImage(named: "OutfitPostPlaceholder")
    )
}
