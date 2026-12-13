import Foundation

/// One shown frame of footage, measured for `VideoFlashLimit`: the means of a grid of cells
/// (`VideoFlashLimit.cellsPerSide` a side, row by row) — the relative luminance, the legacy red signal,
/// and linear red, green and blue. It reads the picture as plain bytes, four to a pixel in the
/// order blue, green, red, alpha, which is how a video output hands a frame over; it knows no
/// video framework, so the same arithmetic runs in a test on a picture made by hand.
///
/// A small picture is enough and is what the caller should ask for (64 pixels a side: eight to a
/// cell): the limit counts cell means, and a mean does not get better with more pixels. The
/// cell means and the fixed pattern sample are reused between frames.
public struct VideoFlashCells: Sendable {
    /// The cells' relative luminance, 0 … 1.
    public private(set) var luminance: [Double]
    /// The cells' red signal: the mean of linear R − G − B, each pixel never under 0.
    public private(set) var red: [Double]
    /// The cells' linear red, green and blue.
    public private(set) var color: VideoFlashLimit.ColorCells

    /// A fixed, evenly spaced sample of the image retains local polarity. Opposite
    /// changes within the same coarse cell can leave its average completely still.
    static let patternSide = 32
    struct PatternSample: Sendable {
        var luminance: Float = 0
        var red: Float = 0
        var chroma = Chromaticity()
    }

    /// WCAG 2.2, Understanding 2.3.1, note 3. Linear sRGB → XYZ D65 → CIE 1976 u′v′.
    /// Black has no chromaticity. Treat it as neutral D65 so cuts to black count too.
    struct Chromaticity: Sendable {
        var u = 0.19783
        var v = 0.46832
        var saturated = false

        init() {}

        init(red r: Double, green g: Double, blue b: Double) {
            guard r + g + b > 0 else { return }
            saturated = r >= 4 * (g + b)
            let x = 0.4123908 * r + 0.3575843 * g + 0.1804808 * b
            let y = 0.2126390 * r + 0.7151687 * g + 0.0721923 * b
            let z = 0.0193308 * r + 0.1191948 * g + 0.9505322 * b
            let divisor = x + 15 * y + 3 * z
            u = 4 * x / divisor
            v = 9 * y / divisor
        }

        func squaredDistance(to other: Self) -> Double {
            let du = u - other.u, dv = v - other.v
            return du * du + dv * dv
        }
    }
    private(set) var pattern = Array(repeating: PatternSample(), count: patternSide * patternSide)

    /// The pixels a side a caller should ask a video output for.
    public static let pixelsPerSide = 64
    /// Bytes to a pixel: blue, green, red, alpha.
    public static let bytesPerPixel = 4

    /// Every 8-bit level as linear light, so a pixel costs three look-ups and no power function.
    private static let linearLevels: [Double] = (0..<256).map { (level: Int) -> Double in
        VideoFlashLimit.linear(Double(level) / 255)
    }

    public init() {
        let count = VideoFlashLimit.cellsPerSide * VideoFlashLimit.cellsPerSide
        let empty = [Double](repeating: 0, count: count)
        luminance = empty
        red = empty
        color = VideoFlashLimit.ColorCells(red: empty, green: empty, blue: empty)
    }

    /// Measures a picture `width` by `height` pixels whose rows are `bytesPerRow` bytes apart.
    /// False, with the cells left as they were, when the picture is smaller than the grid, a row
    /// is shorter than its pixels, or the bytes do not hold every row — a frame that cannot be
    /// read is not counted as a dark one.
    @discardableResult
    public mutating func measure(bgra bytes: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int) -> Bool {
        let side = VideoFlashLimit.cellsPerSide
        guard width >= side, height >= side, width <= 16_384, height <= 16_384,
              bytesPerRow >= width * Self.bytesPerPixel else { return false }
        let activeRow = width * Self.bytesPerPixel
        guard bytes.count >= activeRow, height - 1 <= (bytes.count - activeRow) / bytesPerRow else { return false }
        let levels = Self.linearLevels
        for row in 0..<side {
            let top = row * height / side
            let bottom = (row + 1) * height / side
            for column in 0..<side {
                let left = column * width / side
                let right = (column + 1) * width / side
                var redSum = 0.0
                var greenSum = 0.0
                var blueSum = 0.0
                var signalSum = 0.0
                for y in top..<bottom {
                    var offset = y * bytesPerRow + left * Self.bytesPerPixel
                    for _ in left..<right {
                        let blue = levels[Int(bytes[offset])]
                        let green = levels[Int(bytes[offset + 1])]
                        let redLevel = levels[Int(bytes[offset + 2])]
                        redSum += redLevel
                        greenSum += green
                        blueSum += blue
                        signalSum += Swift.max(0, redLevel - green - blue)
                        offset += Self.bytesPerPixel
                    }
                }
                // Each cell holds at least one pixel: the picture is at least the grid's size.
                let pixels = Double((bottom - top) * (right - left))
                let cell = row * side + column
                let redMean = redSum / pixels
                let greenMean = greenSum / pixels
                let blueMean = blueSum / pixels
                color.red[cell] = redMean
                color.green[cell] = greenMean
                color.blue[cell] = blueMean
                red[cell] = signalSum / pixels
                // A sum of linear light commutes with the mean, so this is the cell's own luminance.
                let weighted: Double = 0.2126 * redMean + 0.7152 * greenMean + 0.0722 * blueMean
                luminance[cell] = Swift.min(1, weighted)
            }
        }
        // The centre of each equal-area bin in the decoded frame, including small frames
        // with repeated samples. Respect row padding and the same sRGB transfer as the grid.
        let patternSide = Self.patternSide
        for row in 0..<patternSide {
            let y = (2 * row + 1) * height / (2 * patternSide)
            for column in 0..<patternSide {
                let x = (2 * column + 1) * width / (2 * patternSide)
                let pixel = y * bytesPerRow + x * Self.bytesPerPixel
                let blue = levels[Int(bytes[pixel])]
                let green = levels[Int(bytes[pixel + 1])]
                let red = levels[Int(bytes[pixel + 2])]
                pattern[row * patternSide + column] = PatternSample(
                    luminance: Float(0.2126 * red + 0.7152 * green + 0.0722 * blue),
                    red: Float(Swift.max(0, red - green - blue)),
                    chroma: Chromaticity(red: red, green: green, blue: blue))
            }
        }
        return true
    }
}

extension VideoFlashLimit {
    /// Takes one measured frame and answers the gain. `blended` says that another picture is drawn
    /// with the footage — the Field layer over it. Only then can a swing of the footage's green or
    /// blue move a red signal that is not its own, and only then do the seven color sums count
    /// (`colorCombinations`). Footage shown by itself, on black, is counted by its luminance and its
    /// own red, including sampled chromatic excursions. The sums run at the red steps on every color, grey too: handed
    /// over always, they took a bright picture flickering by one stored level (231 and up) for a
    /// flash, and ordinary footage went dark.
    @discardableResult
    public mutating func next(time: Double, frame: VideoFlashCells, blended: Bool) -> Double {
        nextMeasured(time: time, cells: frame.luminance, redCells: frame.red, colorCells: blended ? frame.color : nil,
                     cellsPerSide: VideoFlashLimit.cellsPerSide, pattern: frame.pattern)
    }
}

/// The flash limit as a shown picture uses it, look by look: a new frame is measured and counted;
/// a frame that is only held on screen is counted while the gain is lowered — so a picture that was
/// dimmed comes back after the film stops instead of staying dark — and otherwise only lets time
/// pass, so what changed before a long still is over when the picture changes again.
/// The caller says the time on the display's clock; a media clock would make a strobe look slower
/// at a faster playback rate.
public struct VideoFlashWatch: Sendable {
    private var cells = VideoFlashCells()
    private var limit = VideoFlashLimit()
    private var hasMeasured = false
    /// Another picture is drawn with the footage now (the Field layer); the caller keeps it
    /// current. See `VideoFlashLimit.next(time:frame:blended:)`.
    public var isBlended = false

    public init() {}

    /// The gain the picture may be shown at now.
    public var gain: Double { limit.gain }

    /// A new frame is on screen at `time`. Answers the gain; a frame that cannot be read is not
    /// counted and leaves the gain where it is.
    @discardableResult
    public mutating func show(bgra bytes: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int,
                              at time: Double) -> Double {
        measuredGain(bgra: bytes, width: width, height: height, bytesPerRow: bytesPerRow, at: time) ?? limit.gain
    }

    fileprivate mutating func measuredGain(bgra bytes: UnsafeRawBufferPointer, width: Int, height: Int,
                                            bytesPerRow: Int, at time: Double) -> Double? {
        guard cells.measure(bgra: bytes, width: width, height: height, bytesPerRow: bytesPerRow) else { return nil }
        hasMeasured = true
        return limit.next(time: time, frame: cells, blended: isBlended)
    }

    fileprivate mutating func showBlack(at time: Double) {
        cells = Self.black
        hasMeasured = true
        limit.next(time: time, frame: cells, blended: isBlended)
    }

    private static let black = VideoFlashCells()

    /// No new frame at `time`: the last one is still on screen, or nothing is. Answers the gain.
    @discardableResult
    public mutating func hold(at time: Double) -> Double {
        guard hasMeasured else { return limit.gain }
        guard limit.gain < 1 else {
            limit.rest(time: time)
            return limit.gain
        }
        return limit.next(time: time, frame: cells, blended: isBlended)
    }
}

/// The last picture permitted on the monitor, together with its display gain. A decoder can
/// advance independently; only a successful measurement replaces the picture the view can read.
public struct VideoFramePresentation<Picture> {
    public private(set) var picture: Picture?
    private var watch = VideoFlashWatch()
    private var showingBlack = false

    public init() {}

    public var gain: Double { watch.gain }

    @discardableResult
    public mutating func present(_ candidate: Picture, measuring bytes: UnsafeRawBufferPointer,
                                 width: Int, height: Int, bytesPerRow: Int, blended: Bool, at time: Double) -> Bool {
        watch.isBlended = blended
        guard watch.measuredGain(bgra: bytes, width: width, height: height, bytesPerRow: bytesPerRow,
                                 at: time) != nil else { return false }
        picture = candidate
        showingBlack = false
        return true
    }

    public mutating func hold(blended: Bool, at time: Double) {
        watch.isBlended = blended
        if picture == nil && !showingBlack {
            watch.showBlack(at: time)
            showingBlack = true
        } else {
            watch.hold(at: time)
        }
    }

    /// A change of file or a gap drops the previous frame. The first draw of a gap counts the
    /// transition to black. A cut directly to another measured picture preserves the history.
    public mutating func discardPicture() {
        picture = nil
    }
}
