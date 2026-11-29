// Geometry and colour value types. Everything is in DIPs (1/96 inch).

public struct Point: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public static let zero = Point(0, 0)
    public static func + (a: Point, b: Point) -> Point { Point(a.x + b.x, a.y + b.y) }
    public static func - (a: Point, b: Point) -> Point { Point(a.x - b.x, a.y - b.y) }
}

public struct Size: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public init(_ width: Double, _ height: Double) { self.width = width; self.height = height }
    public init(width: Double, height: Double) { self.width = width; self.height = height }
    public static let zero = Size(0, 0)
}

public struct Insets: Equatable, Sendable {
    public var top: Double, left: Double, bottom: Double, right: Double
    public init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) {
        self.top = top; self.left = left; self.bottom = bottom; self.right = right
    }
    public init(_ all: Double) { self.init(top: all, left: all, bottom: all, right: all) }
    public init(horizontal: Double, vertical: Double) {
        self.init(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }
    public static let zero = Insets()
}

public struct Rect: Equatable, Sendable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(_ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.init(x, y, width, height)
    }
    public init(origin: Point, size: Size) { self.init(origin.x, origin.y, size.width, size.height) }
    public static let zero = Rect(0, 0, 0, 0)

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
    public var origin: Point { Point(x, y) }
    public var size: Size { Size(width, height) }
    public var center: Point { Point(midX, midY) }
    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public func contains(_ p: Point) -> Bool { p.x >= x && p.x < maxX && p.y >= y && p.y < maxY }
    public func offsetBy(_ dx: Double, _ dy: Double) -> Rect { Rect(x + dx, y + dy, width, height) }
    public func inset(_ i: Insets) -> Rect {
        Rect(x + i.left, y + i.top, max(0, width - i.left - i.right), max(0, height - i.top - i.bottom))
    }
    public func inset(_ d: Double) -> Rect { inset(Insets(d)) }
    public func intersection(_ o: Rect) -> Rect {
        let nx = max(x, o.x), ny = max(y, o.y)
        let mx = min(maxX, o.maxX), my = min(maxY, o.maxY)
        return mx > nx && my > ny ? Rect(nx, ny, mx - nx, my - ny) : .zero
    }
    public func intersects(_ o: Rect) -> Bool { !intersection(o).isEmpty }
    public func union(_ o: Rect) -> Rect {
        if isEmpty { return o }
        if o.isEmpty { return self }
        let nx = min(x, o.x), ny = min(y, o.y)
        return Rect(nx, ny, max(maxX, o.maxX) - nx, max(maxY, o.maxY) - ny)
    }
    /// A rect of `size` centred inside this one.
    public func centered(_ size: Size) -> Rect {
        Rect(midX - size.width / 2, midY - size.height / 2, size.width, size.height)
    }
    /// Splits off a slice of the given thickness from an edge; returns (slice, remainder).
    public func sliceLeft(_ w: Double) -> (Rect, Rect) {
        let a = min(w, width)
        return (Rect(x, y, a, height), Rect(x + a, y, width - a, height))
    }
    public func sliceRight(_ w: Double) -> (Rect, Rect) {
        let a = min(w, width)
        return (Rect(maxX - a, y, a, height), Rect(x, y, width - a, height))
    }
    public func sliceTop(_ h: Double) -> (Rect, Rect) {
        let a = min(h, height)
        return (Rect(x, y, width, a), Rect(x, y + a, width, height - a))
    }
    public func sliceBottom(_ h: Double) -> (Rect, Rect) {
        let a = min(h, height)
        return (Rect(x, maxY - a, width, a), Rect(x, y, width, height - a))
    }
}

@inline(__always) public func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), hi) }

public struct Color: Equatable, Sendable {
    public var r: Double, g: Double, b: Double, a: Double
    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    /// 0xRRGGBB with optional alpha.
    public init(hex: UInt32, alpha: Double = 1) {
        self.init(Double((hex >> 16) & 255) / 255, Double((hex >> 8) & 255) / 255, Double(hex & 255) / 255, alpha)
    }
    public func withAlpha(_ alpha: Double) -> Color { Color(r, g, b, alpha) }
    public func mixed(with o: Color, _ t: Double) -> Color {
        Color(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t, a + (o.a - a) * t)
    }
    public func lighter(_ t: Double) -> Color { mixed(with: Color(1, 1, 1, a), t) }
    public func darker(_ t: Double) -> Color { mixed(with: Color(0, 0, 0, a), t) }
    public var rgbHex: UInt32 {
        (UInt32(clamp(r, 0, 1) * 255 + 0.5) << 16) | (UInt32(clamp(g, 0, 1) * 255 + 0.5) << 8) | UInt32(clamp(b, 0, 1) * 255 + 0.5)
    }
    public static let clear = Color(0, 0, 0, 0)
    public static let black = Color(0, 0, 0)
    public static let white = Color(1, 1, 1)
}
