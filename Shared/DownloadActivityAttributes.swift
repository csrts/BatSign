//
//  DownloadActivityAttributes.swift
//  Feather
//
//  The shape of the live job status, shared by the app that publishes it and
//  the widget extension that draws it in the Dynamic Island and on the Lock
//  Screen. This file is compiled into *both* targets — that is the contract; if
//  the two sides ever disagree about the payload, the activity silently never
//  renders.
//
//  The payload carries raw facts — a fraction, byte counts, a stage index, the
//  moment the phase began — and the widget formats them. That keeps the payload
//  small (well under ActivityKit's 4 KB) and lets the card move on its own:
//  `Text(timerInterval:)` counts the elapsed time of a silent phase with no push
//  at all.
//
//  It also carries the mark itself. The bat has to be visible on the island and
//  on the Lock Screen, and a widget extension cannot load the app's own assets,
//  so the shape is drawn here, in code, once, and both targets get the same
//  bat.
//

import Foundation
import ActivityKit
import SwiftUI

struct DownloadActivityAttributes: ActivityAttributes {
	/// Everything that changes while the job runs. ActivityKit pushes a new copy
	/// to the extension on every update, so it stays deliberately small.
	///
	/// Decoding is tolerant: every field but the phase and the name has a
	/// default, so a card started by an older build (which carried `detail`,
	/// `wave` and `progressKnown`) still renders, and a newer payload landing on
	/// it does too.
	struct ContentState: Codable, Hashable {
		/// Raw values are part of the wire format — do not rename them.
		enum Phase: String, Codable, Hashable, CaseIterable {
			case downloading
			/// Shown as "Preparing": unpacking the package.
			case unpacking
			case signing
			/// Re-signing an app that is already in the Library.
			case updating
			case installing
			case finished
			case failed

			var title: String {
				switch self {
				case .downloading: 	return String(localized: "Downloading")
				case .unpacking: 	return String(localized: "Preparing")
				case .signing: 		return String(localized: "Signing")
				case .updating: 	return String(localized: "Updating")
				case .installing: 	return String(localized: "Installing")
				case .finished: 	return String(localized: "Installed")
				case .failed: 		return String(localized: "Failed")
				}
			}

			/// A short label for places with no room for a title.
			var compact: String {
				switch self {
				case .downloading: 	return String(localized: "DL", comment: "Compact Live Activity label: downloading")
				case .unpacking: 	return String(localized: "PREP", comment: "Compact Live Activity label: preparing")
				case .signing: 		return String(localized: "SIGN", comment: "Compact Live Activity label: signing")
				case .updating: 	return String(localized: "UPDT", comment: "Compact Live Activity label: updating")
				case .installing: 	return String(localized: "INST", comment: "Compact Live Activity label: installing")
				case .finished: 	return "100%"
				case .failed: 		return "!"
				}
			}

			/// The SF Symbol that stands for the phase.
			var symbol: String {
				switch self {
				case .downloading: 	return "arrow.down.circle"
				case .unpacking: 	return "archivebox"
				case .signing: 		return "signature"
				case .updating: 	return "arrow.triangle.2.circlepath"
				case .installing: 	return "square.and.arrow.down"
				case .finished: 	return "checkmark.circle.fill"
				case .failed: 		return "exclamationmark.triangle.fill"
				}
			}

			/// Whether the work is still moving.
			var isActive: Bool {
				switch self {
				case .finished, .failed: return false
				default: return true
				}
			}
		}

		var phase: Phase
		/// Name of the app being worked on.
		var appName: String
		/// 0…1. Meaningful only when `isDeterminate` is true.
		var progress: Double
		/// Whether `progress` is a real fraction somebody measured.
		var isDeterminate: Bool

		/// The transfer's bytes, for the downloading phase. The widget formats
		/// them; the app never sends a preformatted string.
		var bytesDone: Int64?
		var bytesTotal: Int64?
		var bytesPerSecond: Double?

		/// The signing pipeline's stage (`SigningHandler.Stage.rawValue`) and
		/// where it sits, 1-based, in the stages of the phase.
		var stage: String?
		var stageIndex: Int?
		var stageCount: Int?

		/// When the current phase began. Drives the self-updating elapsed timer.
		var phaseStartedAt: Date
		/// When the job (the card) began.
		var jobStartedAt: Date

		/// "Turbo", "Balanced", "Speed", "None", or the install route.
		var mode: String?
		/// How many other jobs are queued behind this one.
		var queued: Int
		/// The app's place in a multi-sign run, 1-based, and the run's size.
		var runIndex: Int?
		var runTotal: Int?
		/// Why the job failed. Set only on `.failed`.
		var errorMessage: String?

		init(
			phase: Phase,
			appName: String,
			progress: Double = 0,
			isDeterminate: Bool = false,
			bytesDone: Int64? = nil,
			bytesTotal: Int64? = nil,
			bytesPerSecond: Double? = nil,
			stage: String? = nil,
			stageIndex: Int? = nil,
			stageCount: Int? = nil,
			phaseStartedAt: Date = Date(),
			jobStartedAt: Date = Date(),
			mode: String? = nil,
			queued: Int = 0,
			runIndex: Int? = nil,
			runTotal: Int? = nil,
			errorMessage: String? = nil
		) {
			self.phase = phase
			self.appName = appName
			self.progress = progress
			self.isDeterminate = isDeterminate
			self.bytesDone = bytesDone
			self.bytesTotal = bytesTotal
			self.bytesPerSecond = bytesPerSecond
			self.stage = stage
			self.stageIndex = stageIndex
			self.stageCount = stageCount
			self.phaseStartedAt = phaseStartedAt
			self.jobStartedAt = jobStartedAt
			self.mode = mode
			self.queued = queued
			self.runIndex = runIndex
			self.runTotal = runTotal
			self.errorMessage = errorMessage
		}

		private enum CodingKeys: String, CodingKey {
			case phase, appName, progress, isDeterminate
			case bytesDone, bytesTotal, bytesPerSecond
			case stage, stageIndex, stageCount
			case phaseStartedAt, jobStartedAt
			case mode, queued, runIndex, runTotal, errorMessage
		}

		/// Keys only an older build wrote.
		private enum LegacyKeys: String, CodingKey {
			case progressKnown
			case detail
		}

		init(from decoder: Decoder) throws {
			let c = try decoder.container(keyedBy: CodingKeys.self)
			let legacy = try decoder.container(keyedBy: LegacyKeys.self)

			phase = (try? c.decode(Phase.self, forKey: .phase)) ?? .downloading
			appName = (try? c.decodeIfPresent(String.self, forKey: .appName)) ?? ""
			progress = (try? c.decodeIfPresent(Double.self, forKey: .progress)) ?? 0

			if let determinate = try? c.decodeIfPresent(Bool.self, forKey: .isDeterminate) {
				isDeterminate = determinate
			} else if let known = try? legacy.decodeIfPresent(Bool.self, forKey: .progressKnown) {
				isDeterminate = known
			} else {
				// An old card that never said: only the phases that had a
				// fraction of their own carried a real one.
				isDeterminate = phase == .downloading || phase == .installing || phase == .finished
			}

			bytesDone = try? c.decodeIfPresent(Int64.self, forKey: .bytesDone)
			bytesTotal = try? c.decodeIfPresent(Int64.self, forKey: .bytesTotal)
			bytesPerSecond = try? c.decodeIfPresent(Double.self, forKey: .bytesPerSecond)
			stage = try? c.decodeIfPresent(String.self, forKey: .stage)
			stageIndex = try? c.decodeIfPresent(Int.self, forKey: .stageIndex)
			stageCount = try? c.decodeIfPresent(Int.self, forKey: .stageCount)

			let now = Date()
			phaseStartedAt = (try? c.decodeIfPresent(Date.self, forKey: .phaseStartedAt)) ?? now
			jobStartedAt = (try? c.decodeIfPresent(Date.self, forKey: .jobStartedAt)) ?? phaseStartedAt

			mode = try? c.decodeIfPresent(String.self, forKey: .mode)
			queued = (try? c.decodeIfPresent(Int.self, forKey: .queued)) ?? 0
			runIndex = try? c.decodeIfPresent(Int.self, forKey: .runIndex)
			runTotal = try? c.decodeIfPresent(Int.self, forKey: .runTotal)
			errorMessage = try? c.decodeIfPresent(String.self, forKey: .errorMessage)
			if errorMessage == nil, phase == .failed,
			   let detail = try? legacy.decodeIfPresent(String.self, forKey: .detail), !detail.isEmpty {
				errorMessage = detail
			}
		}

		func encode(to encoder: Encoder) throws {
			var c = encoder.container(keyedBy: CodingKeys.self)
			try c.encode(phase, forKey: .phase)
			try c.encode(appName, forKey: .appName)
			try c.encode(progress, forKey: .progress)
			try c.encode(isDeterminate, forKey: .isDeterminate)
			try c.encodeIfPresent(bytesDone, forKey: .bytesDone)
			try c.encodeIfPresent(bytesTotal, forKey: .bytesTotal)
			try c.encodeIfPresent(bytesPerSecond, forKey: .bytesPerSecond)
			try c.encodeIfPresent(stage, forKey: .stage)
			try c.encodeIfPresent(stageIndex, forKey: .stageIndex)
			try c.encodeIfPresent(stageCount, forKey: .stageCount)
			try c.encode(phaseStartedAt, forKey: .phaseStartedAt)
			try c.encode(jobStartedAt, forKey: .jobStartedAt)
			try c.encodeIfPresent(mode, forKey: .mode)
			try c.encode(queued, forKey: .queued)
			try c.encodeIfPresent(runIndex, forKey: .runIndex)
			try c.encodeIfPresent(runTotal, forKey: .runTotal)
			try c.encodeIfPresent(errorMessage, forKey: .errorMessage)
		}
	}

	/// Stable identity for the activity: one per job, keyed by the store app id
	/// so a re-download reuses the same activity instead of stacking a second.
	var appID: String
}

// MARK: - Presentation helpers

extension DownloadActivityAttributes.ContentState {
	/// Clamped, because a value briefly out of range would make the bar jump.
	var clampedProgress: Double {
		guard progress.isFinite else { return 0 }
		return min(max(progress, 0), 1)
	}

	/// Whether the card should draw a measured fraction.
	var showsFraction: Bool {
		phase == .finished || (isDeterminate && phase != .failed)
	}

	/// The fraction to draw: 1 for a finished job.
	var displayFraction: Double {
		phase == .finished ? 1 : clampedProgress
	}

	/// Whether the phase has a stepped stage bar instead of a fraction.
	var hasStages: Bool {
		guard let stageIndex, let stageCount else { return false }
		return stageCount > 0 && stageIndex > 0
	}

	/// "2/4", for a phase with stages.
	var stageStepText: String? {
		guard hasStages, let stageIndex, let stageCount else { return nil }
		return "\(min(stageIndex, stageCount))/\(stageCount)"
	}

	/// The words for the current signing stage.
	var stageTitle: String? {
		guard let stage else { return nil }
		switch stage {
		case "preparing": return String(localized: "Preparing the package")
		case "modifying": return String(localized: "Modifying the app")
		case "sealing": return String(localized: "Sealing the signature")
		case "finishing": return String(localized: "Finishing up")
		default: return nil
		}
	}

	/// "12.4 MB / 48 MB · 3.1 MB/s", or nil when there is no byte count.
	var bytesLine: String? {
		Self.bytesLine(done: bytesDone, total: bytesTotal, rate: bytesPerSecond)
	}

	static func bytesLine(done: Int64?, total: Int64?, rate: Double?) -> String? {
		guard let done, done > 0 else { return nil }
		let doneText = byteFormatter.string(fromByteCount: done)
		var line: String
		if let total, total > 0 {
			let totalText = byteFormatter.string(fromByteCount: total)
			line = String(localized: "\(doneText) / \(totalText)", comment: "Bytes downloaded / total bytes")
		} else {
			line = doneText
		}
		if let rate, rate.isFinite, rate > 1024 {
			let rateText = byteFormatter.string(fromByteCount: Int64(rate))
			line += " · " + String(localized: "\(rateText)/s", comment: "Transfer rate per second")
		}
		return line
	}

	/// "2 of 5" in a run, "+3 more" for a queue, else nil.
	var queueLine: String? {
		if let runIndex, let runTotal, runTotal > 1 {
			return String(localized: "\(runIndex) of \(runTotal)", comment: "Position of the app in a multi-sign run")
		}
		if queued > 0 {
			return String(localized: "+\(queued) more", comment: "Number of other jobs waiting")
		}
		return nil
	}

	/// The line under the bar: what is being measured, the stage, or why it
	/// failed.
	var secondaryLine: String {
		switch phase {
		case .failed:
			return errorMessage ?? String(localized: "Something went wrong")
		case .finished:
			return String(localized: "Ready on your Home Screen")
		case .downloading:
			return bytesLine ?? String(localized: "Connecting…")
		case .unpacking:
			return String(localized: "Unpacking the app")
		case .signing, .updating:
			return stageTitle ?? (phase == .updating
				? String(localized: "Signing the update")
				: String(localized: "Signing the app"))
		case .installing:
			return isDeterminate
				? String(localized: "Handing the package to iOS")
				: String(localized: "Finishing…")
		}
	}

	/// The formatter every byte count on the card goes through.
	static let byteFormatter: ByteCountFormatter = {
		let formatter = ByteCountFormatter()
		formatter.countStyle = .file
		formatter.allowedUnits = [.useKB, .useMB, .useGB]
		formatter.isAdaptive = true
		return formatter
	}()
}

// MARK: - The mark
//
// The two types below are the single source of truth for the bat's geometry:
// the app draws them, the widget extension draws them, and `scripts/make-icon.sh`
// cuts them out of this file to draw the app icon. The markers are what the
// script keys on — do not move or reword them without updating it.
// BENCH-MARK-GEOMETRY-BEGIN

/// The BatSign bat: two ears, two swept wings and a body that comes to a point.
///
/// Only one half is authored — the right — and the left is that half mirrored
/// about the centre line, so the two sides cannot drift apart the way two
/// hand-drawn halves do. The whole thing scales from the island's 15-pt glyph to
/// the app icon without a bitmap anywhere.
///
/// The geometry is traced, not invented. The outline is read off the reference
/// artwork, mirrored onto an exact centre line, simplified and re-fitted as
/// Béziers with the corners left sharp; the fit sits within 1.2 px of the
/// drawing it came from, a quarter of one per cent of the bat's width and below
/// what a 1024-px icon can resolve. Cutting the same shape by hand — which is
/// what the earlier versions did — kept producing a stepped head, because the
/// eye cannot place a Bézier control point and a raster can.
///
/// Every landmark is still load-bearing:
///
///  * The ears are short uprights a third of the way out from the centre, with
///    a shallow dip between them. Wider or taller ears turn the head into a
///    crown, or into three spikes.
///
///  * The shoulder is a soft corner where the leading edge leaves the body and
///    runs almost straight out and down to the tip, which is the outer extreme
///    at mid-height.
///
///  * The underside returns in a shallow scallop, turns at the membrane's
///    trailing point and folds into the hip before the flank drops to the tail.
///    That fold — rather than a row of finger points — is what a membrane looks
///    like, and it is still legible at 17 pt where scallops turn into noise.
///
/// Everything here is in a 100 × 100 box. The mark is 100 wide by 50.4 tall, on
/// y 24.8…75.2, so a square frame centres it and the icon script can size it off
/// its own bounding box.
struct BatMark: Shape {
	func path(in rect: CGRect) -> Path {
		let half = BatHalf().path(in: rect)

		// Mirror about the vertical centre, written out rather than composed:
		// `x' = -x + 2·midX`. The chainable builders flip the transform they are
		// called on, and which end of the chain wins is exactly the kind of thing
		// that is not worth being clever about in a shape.
		var mirror = CGAffineTransform.identity
		mirror.a = -1
		mirror.tx = 2 * rect.midX

		var path = Path()
		path.addPath(half)
		path.addPath(half, transform: mirror)
		return path
	}
}

/// The right half of the mark, closed along the centre line.
private struct BatHalf: Shape {
	func path(in rect: CGRect) -> Path {
		var path = Path()

		// Authored in a 100 × 100 box, then fitted to whatever it is given.
		let scale = min(rect.width, rect.height) / 100
		let originX = rect.midX - 50 * scale
		let originY = rect.midY - 50 * scale

		func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
			CGPoint(x: originX + x * scale, y: originY + y * scale)
		}

		// Traced from the reference silhouette instead of cut by hand: the outline is
		// read off the image, mirrored onto an exact centre line, simplified and
		// re-fitted as Béziers with the ear, the wing tip and the tail left sharp.
		// 100 units of bat width, x from the centre line, y 24.78…75.22.
		path.move(to: point(50.00, 29.31))
		path.addCurve(to: point(51.51, 29.31), control1: point(50.25, 29.31), control2: point(50.75, 29.49))
		path.addCurve(to: point(54.53, 28.23), control1: point(52.26, 29.13), control2: point(53.38, 28.99))
		// The ear tip: a corner, not a curve. It is the same height as the wing's
		// shoulder and only a little above the dip, which is what keeps the head
		// from reading as a crown.
		path.addCurve(to: point(58.41, 24.78), control1: point(55.68, 27.48), control2: point(58.41, 24.78))
		path.addCurve(to: point(60.13, 25.00), control1: point(58.41, 24.78), control2: point(60.13, 25.00))
		path.addCurve(to: point(60.88, 26.19), control1: point(60.13, 25.00), control2: point(60.88, 26.19))
		// Down the outside of the ear and into the valley behind the shoulder.
		path.addCurve(to: point(60.99, 37.28), control1: point(60.88, 26.19), control2: point(60.99, 37.28))
		// Out of the valley and along the leading edge: the wing springs from
		// behind the head rather than stepping away from it.
		path.addCurve(to: point(67.03, 35.34), control1: point(60.99, 37.28), control2: point(65.01, 36.21))
		path.addCurve(to: point(73.06, 32.11), control1: point(69.04, 34.48), control2: point(71.52, 33.05))
		path.addCurve(to: point(76.29, 29.74), control1: point(74.60, 31.18), control2: point(75.54, 30.17))
		// The shoulder, where the leading edge stops climbing and falls away. Both
		// sides of it run close to level, so it is a soft corner and not a step.
		path.addCurve(to: point(77.59, 29.53), control1: point(77.05, 29.31), control2: point(77.59, 29.53))
		// The near-straight run out to the wing tip — the mark's outer extreme, at
		// mid-height, which is what makes the silhouette read as swept rather than
		// as a dome.
		path.addCurve(to: point(99.89, 51.83), control1: point(77.59, 29.53), control2: point(99.89, 51.83))
		path.addCurve(to: point(99.89, 53.13), control1: point(99.89, 51.83), control2: point(99.89, 53.13))
		// Around the tip, which is sharp.
		path.addCurve(to: point(98.71, 54.31), control1: point(99.89, 53.13), control2: point(98.71, 54.31))
		path.addCurve(to: point(95.47, 53.66), control1: point(98.71, 54.31), control2: point(96.77, 53.81))
		path.addCurve(to: point(90.95, 53.45), control1: point(94.18, 53.52), control2: point(92.31, 53.38))
		path.addCurve(to: point(87.28, 54.09), control1: point(89.58, 53.52), control2: point(88.40, 53.81))
		path.addCurve(to: point(84.27, 55.17), control1: point(86.17, 54.38), control2: point(85.52, 54.49))
		// The underside, coming back in a shallow scallop.
		path.addCurve(to: point(79.74, 58.19), control1: point(83.01, 55.85), control2: point(81.18, 56.93))
		// The membrane's trailing point: the fold that still reads as a wing at the
		// 15-pt the island draws, where a row of fingers would turn into noise.
		path.addCurve(to: point(75.65, 62.72), control1: point(78.30, 59.45), control2: point(75.65, 62.72))
		path.addCurve(to: point(71.77, 62.07), control1: point(75.65, 62.72), control2: point(73.10, 62.18))
		path.addCurve(to: point(67.67, 62.07), control1: point(70.44, 61.96), control2: point(69.22, 61.85))
		// The hip, then the flank down to the tail — which the mirrored half meets
		// in a point on the centre line.
		path.addCurve(to: point(62.50, 63.36), control1: point(66.13, 62.28), control2: point(63.86, 62.90))
		path.addCurve(to: point(59.48, 64.87), control1: point(61.14, 63.83), control2: point(60.38, 64.33))
		path.addCurve(to: point(57.11, 66.59), control1: point(58.58, 65.41), control2: point(58.14, 65.61))
		path.addCurve(to: point(53.34, 70.80), control1: point(56.09, 67.58), control2: point(54.26, 69.52))
		path.addCurve(to: point(51.62, 74.25), control1: point(52.42, 72.07), control2: point(52.07, 73.51))
		path.addCurve(to: point(50.65, 75.22), control1: point(51.17, 74.98), control2: point(50.65, 75.22))
		path.addCurve(to: point(50.00, 75.22), control1: point(50.65, 75.22), control2: point(50.11, 75.22))
		path.closeSubpath()												// centre line back up

		return path
	}
}

// BENCH-MARK-GEOMETRY-END

/// The mark in BatSign blue, which is what every live status is stamped with —
/// the island, the Lock Screen and the in-app surfaces alike. The phase is
/// carried by the bar and the keyline around it, never by repainting the mark,
/// so the one image a user learns to read for "BatSign is working" is always the
/// same image.
struct BatBadge: View {
	var size: CGFloat = 17
	var color: Color = Color(red: 0.04, green: 0.52, blue: 1.00)

	var body: some View {
		BatMark()
			.fill(color)
			.frame(width: size, height: size)
	}
}


// MARK: - The palette
//
// The blues the brand is drawn in, and the one tint each phase is allowed to
// take. Static colours only: a Live Activity is rendered as a snapshot and
// ignores (iOS 16) or caps (iOS 17+) custom animations, so nothing here moves on
// its own. Motion on the card comes from system transitions (numeric text,
// symbol replacement) and the self-updating timer text.

/// One colour of the palette, in components.
struct BatHue {
	var r: Double
	var g: Double
	var b: Double

	var color: Color { Color(red: r, green: g, blue: b) }
}

enum BatAura {
	static let azure = BatHue(r: 0.04, g: 0.52, b: 1.00)
	static let cyan = BatHue(r: 0.24, g: 0.84, b: 1.00)
	static let indigo = BatHue(r: 0.35, g: 0.42, b: 0.99)
	static let sky = BatHue(r: 0.56, g: 0.78, b: 1.00)
	static let mint = BatHue(r: 0.29, g: 0.87, b: 0.50)
	static let rose = BatHue(r: 1.00, g: 0.36, b: 0.36)

	/// The one colour the phase's words, symbol and bar are drawn in.
	static func tint(_ phase: DownloadActivityAttributes.ContentState.Phase) -> Color {
		switch phase {
		case .finished:		return mint.color
		case .failed:		return rose.color
		case .unpacking:	return cyan.color
		case .signing:		return indigo.color
		case .installing:	return sky.color
		case .updating:		return sky.color
		case .downloading:	return azure.color
		}
	}
}

/// The soft light behind the mark, in the colour of whatever is running.
struct BatGlow: View {
	var phase: DownloadActivityAttributes.ContentState.Phase
	var size: CGFloat = 26
	var intensity: Double = 0.55

	var body: some View {
		Circle()
			.fill(
				RadialGradient(
					colors: [
						BatAura.tint(phase).opacity(intensity),
						BatAura.tint(phase).opacity(0)
					],
					center: .center,
					startRadius: 0,
					endRadius: size / 2
				)
			)
			.frame(width: size, height: size)
			.blur(radius: size / 8)
	}
}
