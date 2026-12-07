//
//  InstallDrawerBackground.swift
//  Feather
//
//  The install drawer's background (v3): a soft gradient in the app icon's
//  own colours. Three colours are read from the icon (k-means, k = 3), held
//  to HSB ranges per appearance so no icon can make the panel loud or
//  illegible, and drawn as a 3×3 mesh (iOS 18+) or three blurred circles
//  (iOS 16/17) drifting slowly over an opaque base, with a fade at the
//  bottom. The same palette gives the drawer its accent ("pc"): the
//  percentage, the step bar, "View log" and the primary button.
//
//  Every number the design may still move is a named constant in
//  `InstallDrawerTuning`, so a retune is an edit in one place.
//

import SwiftUI
import UIKit

// MARK: - Tuning

enum InstallDrawerTuning {
	// Sampling
	/// The icon is scaled to this many pixels a side before it is read.
	static let sampleSide = 32
	/// Pixels brighter or darker than these are not part of the icon's colour.
	static let skipBrighterThan = 0.95
	static let skipDarkerThan = 0.06
	/// Pixels more transparent than this are the icon's rounded corners.
	static let minAlpha = 0.5
	static let kMeansIterations = 10

	// Low saturation
	/// Below this average saturation the icon is treated as grey...
	static let lowSaturation = 0.12
	/// ...and its hue is kept with this saturation.
	static let lowSaturationRaise = 0.18
	/// A black-and-white icon has no hue: teal-grey (165°).
	static let fallbackHue = 165.0 / 360

	// Light appearance
	static let lightBaseSaturation = 0.06
	static let lightBaseBrightness = 0.99
	static let lightBlobSaturation: ClosedRange<Double> = 0.12...0.28
	static let lightBlobBrightness: ClosedRange<Double> = 0.92...0.98
	static let lightBlobOpacity = 0.9
	/// The bottom fade: white at this opacity at the bottom edge.
	static let lightFadeOpacity = 0.55
	static let lightAccentSaturation = 0.85
	/// The accent's brightness is lowered within this range until it reads
	/// at `accentContrast` against the base.
	static let lightAccentBrightness: ClosedRange<Double> = 0.55...0.65
	static let accentContrast = 4.5

	// Dark appearance
	static let darkBaseSaturation = 0.55
	static let darkBaseBrightness = 0.16
	static let darkBlobSaturation: ClosedRange<Double> = 0.45...0.65
	static let darkBlobBrightness: ClosedRange<Double> = 0.18...0.32
	static let darkBlobOpacity = 0.85
	/// The bottom fade: black at this opacity at the bottom edge.
	static let darkFadeOpacity = 0.35
	static let darkAccentSaturation = 0.55
	static let darkAccentBrightness = 0.95

	/// Where the bottom fade begins, as a fraction of the panel's height.
	static let fadeStart = 0.30

	// States (hex, light / dark)
	static let doneBase: (light: UInt32, dark: UInt32) = (0xF1FAF3, 0x0F2015)
	static let doneC1: (light: UInt32, dark: UInt32) = (0xCDEFD6, 0x1E4A2A)
	static let failedC3: (light: UInt32, dark: UInt32) = (0xFFD3D3, 0x5A1518)
	/// How long a finished job takes to settle (colours and motion).
	static let settleDuration = 0.6

	// Mesh (iOS 18+)
	/// The centre point's drift, in unit coordinates.
	static let meshDrift = 0.08
	static let meshPeriodX: Double = 9
	static let meshPeriodY: Double = 11

	// Circles (iOS 16/17)
	static let circleBlur: CGFloat = 46
	static let circleA = (size: CGSize(width: 300, height: 240), origin: CGPoint(x: -60, y: -80),
						  drift: CGSize(width: 50, height: 30), scale: CGFloat(1.1), period: 9.0)
	static let circleB = (size: CGSize(width: 260, height: 220), origin: CGPoint(x: -70, y: -30),
						  drift: CGSize(width: -40, height: 40), scale: CGFloat(1.0), period: 11.0)
	static let circleC = (size: CGSize(width: 280, height: 220), origin: CGPoint(x: 40, y: -120),
						  drift: CGSize(width: 40, height: -30), scale: CGFloat(1.1), period: 8.0)

	// The log, when it is out: frosted, apart from the gradient.
	static let lightLogFill = Color.white.opacity(0.75)
	static let darkLogFill = Color.black.opacity(0.45)
	static let logCornerRadius: CGFloat = 26

	// Palette cache
	static let cacheDefaultsKey = "BatSign.drawerPalettes"
	static let cacheLimit = 200
}

// MARK: - HSB

struct InstallHSB: Codable, Equatable, Sendable {
	var h: Double
	var s: Double
	var b: Double

	var uiColor: UIColor {
		UIColor(hue: CGFloat(h), saturation: CGFloat(s), brightness: CGFloat(b), alpha: 1)
	}

	var color: Color { Color(uiColor: uiColor) }

	init(h: Double, s: Double, b: Double) {
		self.h = h
		self.s = s
		self.b = b
	}

	init(rgb: UInt32) {
		self.init(r: Double((rgb >> 16) & 0xFF) / 255, g: Double((rgb >> 8) & 0xFF) / 255, b: Double(rgb & 0xFF) / 255)
	}

	init(r: Double, g: Double, b blue: Double) {
		let maxV = max(r, g, blue)
		let minV = min(r, g, blue)
		let delta = maxV - minV
		var hue = 0.0
		if delta > 0 {
			if maxV == r {
				hue = (g - blue) / delta
			} else if maxV == g {
				hue = 2 + (blue - r) / delta
			} else {
				hue = 4 + (r - g) / delta
			}
			hue /= 6
			if hue < 0 { hue += 1 }
		}
		self.init(h: hue, s: maxV == 0 ? 0 : delta / maxV, b: maxV)
	}

	var rgb: (r: Double, g: Double, b: Double) {
		let i = Int(h * 6) % 6
		let f = h * 6 - floor(h * 6)
		let p = b * (1 - s)
		let q = b * (1 - f * s)
		let t = b * (1 - (1 - f) * s)
		switch i {
		case 0: return (b, t, p)
		case 1: return (q, b, p)
		case 2: return (p, b, t)
		case 3: return (p, q, b)
		case 4: return (t, p, b)
		default: return (b, p, q)
		}
	}

	/// WCAG relative luminance.
	var luminance: Double {
		func channel(_ c: Double) -> Double {
			c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
		}
		let (r, g, bl) = rgb
		return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(bl)
	}

	func contrast(with other: InstallHSB) -> Double {
		let a = luminance, b = other.luminance
		return (max(a, b) + 0.05) / (min(a, b) + 0.05)
	}

	/// This colour laid over `base` at `opacity`, as an opaque colour.
	func over(_ base: InstallHSB, opacity: Double) -> InstallHSB {
		let top = rgb, bottom = base.rgb
		return InstallHSB(
			r: bottom.r + (top.r - bottom.r) * opacity,
			g: bottom.g + (top.g - bottom.g) * opacity,
			b: bottom.b + (top.b - bottom.b) * opacity
		)
	}

	func clamped(s sRange: ClosedRange<Double>, b bRange: ClosedRange<Double>) -> InstallHSB {
		InstallHSB(h: h, s: min(max(s, sRange.lowerBound), sRange.upperBound), b: min(max(b, bRange.lowerBound), bRange.upperBound))
	}
}

// MARK: - Palette

/// The icon's three colours, as read: c1 the main colour, c2 the second,
/// c3 the accent. Not yet held to any appearance's ranges.
struct InstallIconPalette: Codable, Equatable, Sendable {
	var c1: InstallHSB
	var c2: InstallHSB
	var c3: InstallHSB

	/// For the icon's shadow and anything else wanting one colour.
	var dominant: InstallHSB { c1 }

	/// Without an icon: the system accent's hue.
	static let fallback = InstallIconPalette(
		c1: InstallHSB(h: 0.58, s: 0.5, b: 0.9),
		c2: InstallHSB(h: 0.62, s: 0.4, b: 0.9),
		c3: InstallHSB(h: 0.54, s: 0.5, b: 0.9)
	)

	/// Read an icon: 32×32, skip near-white / near-black / transparent pixels,
	/// k-means with k = 3 in RGB. Runs off the main thread.
	static func extract(from image: CGImage) -> InstallIconPalette? {
		let side = InstallDrawerTuning.sampleSide
		var bytes = [UInt8](repeating: 0, count: side * side * 4)
		let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
			guard let context = CGContext(
				data: buffer.baseAddress,
				width: side,
				height: side,
				bitsPerComponent: 8,
				bytesPerRow: side * 4,
				space: CGColorSpaceCreateDeviceRGB(),
				bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
			) else { return false }
			context.interpolationQuality = .medium
			context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
			return true
		}
		guard drawn else { return nil }

		var points: [SIMD3<Double>] = []
		points.reserveCapacity(side * side)
		for index in stride(from: 0, to: bytes.count, by: 4) {
			let alpha = Double(bytes[index + 3]) / 255
			guard alpha >= InstallDrawerTuning.minAlpha else { continue }
			let r = min(1, Double(bytes[index]) / 255 / alpha)
			let g = min(1, Double(bytes[index + 1]) / 255 / alpha)
			let b = min(1, Double(bytes[index + 2]) / 255 / alpha)
			let brightness = max(r, g, b)
			guard brightness <= InstallDrawerTuning.skipBrighterThan,
				  brightness >= InstallDrawerTuning.skipDarkerThan else { continue }
			points.append(SIMD3(r, g, b))
		}

		guard points.count >= 3 else {
			// Black and white (or empty): the teal-grey fallback.
			return _lowSaturation(hue: InstallDrawerTuning.fallbackHue, brightness: 0.6)
		}

		let clusters = _kMeans(points, k: 3)
		guard let first = clusters.first else { return nil }
		// The two others: the more saturated one is the accent.
		var rest = Array(clusters.dropFirst())
		while rest.count < 2 { rest.append(first) }
		let colors = rest.map { InstallHSB(r: $0.center.x, g: $0.center.y, b: $0.center.z) }
		let main = InstallHSB(r: first.center.x, g: first.center.y, b: first.center.z)
		let (c2, c3) = colors[0].s >= colors[1].s ? (colors[1], colors[0]) : (colors[0], colors[1])

		let averageSaturation = (main.s + c2.s + c3.s) / 3
		if averageSaturation < InstallDrawerTuning.lowSaturation {
			// Grey: keep a whisper of the hue. With no hue to keep at all
			// (every channel equal), the teal-grey.
			let chromatic = [main, c2, c3].filter { $0.s > 0.02 }
			let hue = chromatic.first?.h ?? InstallDrawerTuning.fallbackHue
			let raise = InstallDrawerTuning.lowSaturationRaise
			return InstallIconPalette(
				c1: InstallHSB(h: hue, s: raise, b: main.b),
				c2: InstallHSB(h: chromatic.count > 1 ? chromatic[1].h : hue, s: raise, b: c2.b),
				c3: InstallHSB(h: chromatic.count > 2 ? chromatic[2].h : hue, s: raise, b: c3.b)
			)
		}
		return InstallIconPalette(c1: main, c2: c2, c3: c3)
	}

	private static func _lowSaturation(hue: Double, brightness: Double) -> InstallIconPalette {
		let raise = InstallDrawerTuning.lowSaturationRaise
		return InstallIconPalette(
			c1: InstallHSB(h: hue, s: raise, b: brightness),
			c2: InstallHSB(h: hue + 0.04 > 1 ? hue + 0.04 - 1 : hue + 0.04, s: raise, b: brightness),
			c3: InstallHSB(h: hue, s: raise, b: brightness)
		)
	}

	private struct Cluster {
		var center: SIMD3<Double>
		var count: Int
	}

	/// Plain k-means, seeded deterministically (the mean, then the farthest
	/// points), so the same icon always gives the same palette. Largest
	/// cluster first.
	private static func _kMeans(_ points: [SIMD3<Double>], k: Int) -> [Cluster] {
		func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
			let d = a - b
			return (d * d).sum()
		}
		let mean = points.reduce(SIMD3<Double>(repeating: 0), +) / Double(points.count)
		var centers: [SIMD3<Double>] = []
		// First seed: the point nearest the mean.
		centers.append(points.min(by: { distance($0, mean) < distance($1, mean) }) ?? mean)
		while centers.count < k {
			let next = points.max(by: { a, b in
				centers.map { distance(a, $0) }.min()! < centers.map { distance(b, $0) }.min()!
			}) ?? mean
			centers.append(next)
		}

		var assignment = [Int](repeating: 0, count: points.count)
		for _ in 0..<InstallDrawerTuning.kMeansIterations {
			var changed = false
			for (index, point) in points.enumerated() {
				var best = 0
				var bestDistance = Double.greatestFiniteMagnitude
				for (c, center) in centers.enumerated() {
					let d = distance(point, center)
					if d < bestDistance { bestDistance = d; best = c }
				}
				if assignment[index] != best { assignment[index] = best; changed = true }
			}
			var sums = [SIMD3<Double>](repeating: SIMD3(repeating: 0), count: k)
			var counts = [Int](repeating: 0, count: k)
			for (index, point) in points.enumerated() {
				sums[assignment[index]] += point
				counts[assignment[index]] += 1
			}
			for c in 0..<k where counts[c] > 0 {
				centers[c] = sums[c] / Double(counts[c])
			}
			if !changed { break }
		}
		var counts = [Int](repeating: 0, count: k)
		for a in assignment { counts[a] += 1 }
		return (0..<k)
			.map { Cluster(center: centers[$0], count: counts[$0]) }
			.filter { $0.count > 0 }
			.sorted { $0.count > $1.count }
	}
}

// MARK: - Persistent cache

/// Palettes by bundle id + version, kept across launches.
@MainActor
enum InstallPaletteCache {
	private static var _memory: [String: InstallIconPalette]?

	private static var _all: [String: InstallIconPalette] {
		get {
			if let memory = _memory { return memory }
			var loaded: [String: InstallIconPalette] = [:]
			if let data = UserDefaults.standard.data(forKey: InstallDrawerTuning.cacheDefaultsKey),
			   let decoded = try? JSONDecoder().decode([String: InstallIconPalette].self, from: data) {
				loaded = decoded
			}
			_memory = loaded
			return loaded
		}
		set {
			var value = newValue
			if value.count > InstallDrawerTuning.cacheLimit {
				// No order is kept; dropping arbitrary entries is fine for a cache.
				for key in value.keys.prefix(value.count - InstallDrawerTuning.cacheLimit) {
					value.removeValue(forKey: key)
				}
			}
			_memory = value
			if let data = try? JSONEncoder().encode(value) {
				UserDefaults.standard.set(data, forKey: InstallDrawerTuning.cacheDefaultsKey)
			}
		}
	}

	static func palette(for key: String) -> InstallIconPalette? {
		_all[key]
	}

	/// `persist` false for keys that mean nothing next launch (the demo).
	static func store(_ palette: InstallIconPalette, for key: String, persist: Bool = true) {
		if persist {
			_all[key] = palette
		} else {
			var memory = _all
			memory[key] = palette
			_memory = memory
		}
	}
}

// MARK: - Resolved colours

/// How the drawer's job stands, as far as the background is concerned.
enum InstallDrawerTone: Equatable {
	case running
	case done
	case failed
}

/// The palette held to one appearance's ranges and one state.
struct InstallDrawerColors: Equatable {
	var base: InstallHSB
	var c1: InstallHSB
	var c2: InstallHSB
	var c3: InstallHSB
	var blobOpacity: Double
	var fade: Color
	/// The accent: percentage, step bar, "View log", primary button.
	var accent: InstallHSB
	/// Text on the primary button.
	var onAccent: Color

	static func resolve(_ palette: InstallIconPalette?, dark: Bool, tone: InstallDrawerTone) -> InstallDrawerColors {
		let palette = palette ?? .fallback
		let T = InstallDrawerTuning.self
		let hue = palette.c1.h

		var base: InstallHSB
		let accent: InstallHSB
		var c1, c2, c3: InstallHSB
		if dark {
			base = InstallHSB(h: hue, s: T.darkBaseSaturation, b: T.darkBaseBrightness)
			c1 = palette.c1.clamped(s: T.darkBlobSaturation, b: T.darkBlobBrightness)
			c2 = palette.c2.clamped(s: T.darkBlobSaturation, b: T.darkBlobBrightness)
			c3 = palette.c3.clamped(s: T.darkBlobSaturation, b: T.darkBlobBrightness)
			accent = InstallHSB(h: hue, s: T.darkAccentSaturation, b: T.darkAccentBrightness)
		} else {
			base = InstallHSB(h: hue, s: T.lightBaseSaturation, b: T.lightBaseBrightness)
			c1 = palette.c1.clamped(s: T.lightBlobSaturation, b: T.lightBlobBrightness)
			c2 = palette.c2.clamped(s: T.lightBlobSaturation, b: T.lightBlobBrightness)
			c3 = palette.c3.clamped(s: T.lightBlobSaturation, b: T.lightBlobBrightness)
			// From the top of the range down, until it reads against the base.
			var candidate = InstallHSB(h: hue, s: T.lightAccentSaturation, b: T.lightAccentBrightness.upperBound)
			while candidate.contrast(with: base) < T.accentContrast,
				  candidate.b > T.lightAccentBrightness.lowerBound {
				candidate.b = max(T.lightAccentBrightness.lowerBound, candidate.b - 0.02)
			}
			accent = candidate
		}

		switch tone {
		case .running:
			break
		case .done:
			base = InstallHSB(rgb: dark ? T.doneBase.dark : T.doneBase.light)
			c1 = InstallHSB(rgb: dark ? T.doneC1.dark : T.doneC1.light)
		case .failed:
			c3 = InstallHSB(rgb: dark ? T.failedC3.dark : T.failedC3.light)
		}

		return InstallDrawerColors(
			base: base,
			c1: c1,
			c2: c2,
			c3: c3,
			blobOpacity: dark ? T.darkBlobOpacity : T.lightBlobOpacity,
			fade: dark ? Color.black.opacity(T.darkFadeOpacity) : Color.white.opacity(T.lightFadeOpacity),
			accent: accent,
			onAccent: dark ? base.color : .white
		)
	}
}

// MARK: - Accent in the environment

struct InstallDrawerAccent: Equatable {
	var color: Color
	var onColor: Color

	static let system = InstallDrawerAccent(color: InstallDrawerStyle.tint, onColor: .white)
}

private struct InstallDrawerAccentKey: EnvironmentKey {
	static let defaultValue = InstallDrawerAccent.system
}

extension EnvironmentValues {
	/// The drawer's icon-derived accent ("pc").
	var installDrawerAccent: InstallDrawerAccent {
		get { self[InstallDrawerAccentKey.self] }
		set { self[InstallDrawerAccentKey.self] = newValue }
	}
}

extension InstallJob {
	/// The background's state for this job.
	var drawerTone: InstallDrawerTone {
		switch outcome {
		case .running: return .running
		case .completed, .imported: return .done
		case .failed: return .failed
		}
	}
}

// MARK: - The background view

/// Opaque base, the colour layer (mesh or circles), the bottom fade.
struct InstallDrawerBackground: View {
	let colors: InstallDrawerColors
	/// Moving (the job is running and Reduce Motion is off).
	let drifts: Bool

	/// The moment motion stopped, so the frame it settles on is the one that
	/// was on screen rather than a jump back to the start.
	@State private var _frozenAt = Date()

	var body: some View {
		ZStack {
			colors.base.color
			TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !drifts)) { context in
				let time = (drifts ? context.date : _frozenAt).timeIntervalSinceReferenceDate
				_layer(time: time)
			}
			LinearGradient(
				stops: [
					.init(color: colors.fade.opacity(0), location: InstallDrawerTuning.fadeStart),
					.init(color: colors.fade, location: 1),
				],
				startPoint: .top,
				endPoint: .bottom
			)
		}
		.animation(.easeInOut(duration: InstallDrawerTuning.settleDuration), value: colors)
		.onChange(of: drifts) { moving in
			if !moving { _frozenAt = Date() }
		}
		.allowsHitTesting(false)
		.accessibilityHidden(true)
	}

	@ViewBuilder
	private func _layer(time: TimeInterval) -> some View {
		if #available(iOS 18.0, *) {
			_mesh(time: time)
		} else {
			_circles(time: time)
		}
	}

	/// Corners and edges: base / c2 / c3; the centre: c1 (with c3 below it).
	@available(iOS 18.0, *)
	private func _mesh(time: TimeInterval) -> some View {
		let T = InstallDrawerTuning.self
		let dx = Float(T.meshDrift * sin(2 * .pi * time / T.meshPeriodX))
		let dy = Float(T.meshDrift * cos(2 * .pi * time / T.meshPeriodY))
		let o = colors.blobOpacity
		let base = colors.base
		func mix(_ c: InstallHSB) -> Color { c.over(base, opacity: o).color }
		return MeshGradient(
			width: 3,
			height: 3,
			points: [
				SIMD2(0, 0), SIMD2(0.5, 0), SIMD2(1, 0),
				SIMD2(0, 0.5), SIMD2(0.5 + dx, 0.5 + dy), SIMD2(1, 0.5),
				SIMD2(0, 1), SIMD2(0.5, 1), SIMD2(1, 1),
			],
			colors: [
				mix(colors.c1), base.color, mix(colors.c2),
				mix(colors.c2), mix(colors.c1), base.color,
				mix(colors.c3), mix(colors.c3), base.color,
			]
		)
	}

	/// Three large blurred circles: top left, top right, bottom left.
	private func _circles(time: TimeInterval) -> some View {
		let T = InstallDrawerTuning.self
		func wave(_ period: Double) -> CGFloat {
			// 0 → 1 → 0, eased like CSS's ease-in-out alternate.
			CGFloat(0.5 - 0.5 * cos(2 * .pi * time / (period * 2)))
		}
		let a = wave(T.circleA.period), b = wave(T.circleB.period), c = wave(T.circleC.period)
		return GeometryReader { geometry in
			ZStack(alignment: .topLeading) {
				Ellipse()
					.fill(colors.c1.color)
					.frame(width: T.circleA.size.width, height: T.circleA.size.height)
					.scaleEffect(1 + (T.circleA.scale - 1) * a)
					.offset(x: T.circleA.origin.x + T.circleA.drift.width * a,
							y: T.circleA.origin.y + T.circleA.drift.height * a)
				Ellipse()
					.fill(colors.c2.color)
					.frame(width: T.circleB.size.width, height: T.circleB.size.height)
					.scaleEffect(1 + (T.circleB.scale - 1) * b)
					.offset(x: geometry.size.width - T.circleB.size.width - T.circleB.origin.x + T.circleB.drift.width * b,
							y: T.circleB.origin.y + T.circleB.drift.height * b)
				Ellipse()
					.fill(colors.c3.color)
					.frame(width: T.circleC.size.width, height: T.circleC.size.height)
					.scaleEffect(1 + (T.circleC.scale - 1) * c)
					.offset(x: T.circleC.origin.x + T.circleC.drift.width * c,
							y: geometry.size.height - T.circleC.size.height - T.circleC.origin.y + T.circleC.drift.height * c)
			}
			.frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
			.blur(radius: T.circleBlur)
			.opacity(colors.blobOpacity)
		}
	}
}

// MARK: - The log's frosted container

/// Light: white 75% over `.regularMaterial`; dark: black 45% over
/// `.thinMaterial`. Keeps the log legible over any gradient.
struct InstallLogIsolation: ViewModifier {
	@Environment(\.colorScheme) private var _colorScheme

	func body(content: Content) -> some View {
		let shape = RoundedRectangle(cornerRadius: InstallDrawerTuning.logCornerRadius, style: .continuous)
		if _colorScheme == .dark {
			content
				.background(InstallDrawerTuning.darkLogFill, in: shape)
				.background(.thinMaterial, in: shape)
				.clipShape(shape)
		} else {
			content
				.background(InstallDrawerTuning.lightLogFill, in: shape)
				.background(.regularMaterial, in: shape)
				.clipShape(shape)
		}
	}
}

// MARK: - Download formatting

enum InstallDownloadFormat {
	/// "88.2 / 142 MB": both numbers in the total's unit, the unit said once.
	static func sizes(done: Int64, total: Int64) -> String {
		let unit: ByteCountFormatter.Units =
			total >= 1_000_000_000 ? .useGB : (total >= 1_000_000 ? .useMB : .useKB)

		let doneFormatter = ByteCountFormatter()
		doneFormatter.countStyle = .file
		doneFormatter.allowedUnits = unit
		doneFormatter.includesUnit = false
		doneFormatter.allowsNonnumericFormatting = false

		let totalFormatter = ByteCountFormatter()
		totalFormatter.countStyle = .file
		totalFormatter.allowedUnits = unit
		totalFormatter.allowsNonnumericFormatting = false

		return "\(doneFormatter.string(fromByteCount: done)) / \(totalFormatter.string(fromByteCount: total))"
	}

	/// "6.4 MB/s"
	static func speed(_ bytesPerSecond: Double) -> String {
		"\(Download.byteFormatter.string(fromByteCount: Int64(bytesPerSecond)))/s"
	}

	/// "about 9 s" / "about 3 min" / "about 2 hr" — coarse on purpose.
	static func eta(_ seconds: Double) -> String {
		if seconds < 60 {
			return .localized("about %lld s", arguments: max(Int(seconds.rounded(.up)), 1))
		}
		let minutes = Int((seconds / 60).rounded())
		if minutes < 60 {
			return .localized("about %lld min", arguments: minutes)
		}
		return .localized("about %lld hr", arguments: Int((Double(minutes) / 60).rounded()))
	}
}
