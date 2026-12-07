//
//  BatSignActivityBundle.swift
//  BatSignLiveActivity
//
//  The Live Activity for a job: the Dynamic Island and Lock Screen side of the
//  status the app publishes. Everything it draws comes from the state in the
//  shared `DownloadActivityAttributes`, so it cannot disagree with the app.
//
//  How the card moves:
//
//  * No custom animations. iOS 16 ignores `.animation` in a Live Activity and
//    iOS 17+ caps it, so every motion here is one the system plays itself on an
//    update: `.contentTransition(.numericText())` rolls the percentage, the
//    phase symbol is replaced with a symbol transition (iOS 17), and the phase
//    title pushes in (iOS 17).
//
//  * Silent phases tick with no pushes at all. `Text(timerInterval:)` counts the
//    time since the phase began, and signing draws a stepped bar from its stage
//    index, so a minutes-long signing stretch visibly moves.
//
//  * Nothing states a figure nobody measured. A fraction is drawn only when the
//    app says it is determinate and the card is not stale.
//

import ActivityKit
import OSLog
import SwiftUI
import WidgetKit

#if DEBUG
/// Reports the size a compact half is laid out at, once, when the island draws it.
///
/// "It fits" is a measurement or it is nothing: the island's compact regions are
/// sized by the system, and the only place that knows what they were given is the
/// extension that filled them. Debug only — the shipping build carries neither the
/// probe nor its log line.
private struct IslandFitProbe: ViewModifier {
	@State private var reported = false
	let name: String

	func body(content: Content) -> some View {
		content.background(
			GeometryReader { proxy in
				Color.clear.onAppear {
					guard !reported else { return }
					reported = true
					Logger(subsystem: "app.batsign.ios.status", category: "islandfit")
						.notice("islandfit: \(name, privacy: .public) drew at \(Int(proxy.size.width.rounded()))x\(Int(proxy.size.height.rounded())) pt")
				}
			}
		)
	}
}

extension View {
	func islandFit(_ name: String) -> some View {
		modifier(IslandFitProbe(name: name))
	}
}
#else
extension View {
	/// Nothing is measured in a shipping build: the call sites stay in place so
	/// the two builds lay out exactly the same view tree, and the probe — which
	/// is the only thing that differs — is not compiled at all.
	func islandFit(_ name: String) -> some View { self }
}
#endif


// MARK: - iOS 17 gates

/// `.contentTransition(.symbolEffect(.replace))` on iOS 17, nothing before.
private struct SymbolReplaceTransition: ViewModifier {
	func body(content: Content) -> some View {
		if #available(iOS 17.0, *) {
			content.contentTransition(.symbolEffect(.replace))
		} else {
			content
		}
	}
}

/// A rolling number: value-aware on iOS 17, the plain numeric transition on 16.
private struct NumericTextTransition: ViewModifier {
	var value: Double

	func body(content: Content) -> some View {
		if #available(iOS 17.0, *) {
			content.contentTransition(.numericText(value: value))
		} else {
			content.contentTransition(.numericText())
		}
	}
}

/// The phase title pushes in from below on iOS 17 and cross-fades before.
private struct PhaseTextTransition: ViewModifier {
	func body(content: Content) -> some View {
		if #available(iOS 17.0, *) {
			content.transition(.push(from: .bottom))
		} else {
			content.transition(.opacity)
		}
	}
}

// MARK: - The widget

@main
struct BatSignActivityBundle: WidgetBundle {
	var body: some Widget {
		BatSignDownloadActivity()
	}
}

typealias LiveState = DownloadActivityAttributes.ContentState

extension LiveState {
	/// The state the number-bearing views read. A stale card's app has stopped
	/// reporting, so its last fraction is not shown as live.
	func displayed(stale: Bool) -> LiveState {
		guard stale, phase.isActive else { return self }
		var copy = self
		copy.isDeterminate = false
		return copy
	}
}

struct BatSignDownloadActivity: Widget {
	var body: some WidgetConfiguration {
		ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
			LockScreenStatusView(state: context.state.displayed(stale: context.isStale))
				.activityBackgroundTint(Color.black.opacity(0.55))
				.activitySystemActionForegroundColor(.white)
		} dynamicIsland: { context in
			let state = context.state.displayed(stale: context.isStale)
			let tint = BatAura.tint(state.phase)

			return DynamicIsland {
				DynamicIslandExpandedRegion(.leading) {
					ZStack {
						BatGlow(phase: state.phase, size: 32, intensity: 0.45)
						BatBadge(size: 18)
					}
					.frame(width: 32, height: 32)
					.padding(.leading, 2)
				}

				DynamicIslandExpandedRegion(.trailing) {
					TrailingFigure(state: state, font: .system(.subheadline, design: .rounded).weight(.bold), timerWidth: 56)
						.padding(.trailing, 2)
						.islandFit("expandedTrailing")
				}

				DynamicIslandExpandedRegion(.center) {
					VStack(alignment: .leading, spacing: 2) {
						Text(state.appName)
							.font(.subheadline.weight(.semibold))
							.lineLimit(1)
							.minimumScaleFactor(0.7)
						PhaseRow(state: state, font: .caption2, symbolSize: 10)
					}
					.frame(maxWidth: .infinity, alignment: .leading)
					.islandFit("expandedCenter")
				}

				DynamicIslandExpandedRegion(.bottom) {
					VStack(spacing: 6) {
						StatusBar(state: state)
						SecondaryRow(state: state)
					}
				}
			} compactLeading: {
				ZStack {
					BatGlow(phase: state.phase, size: 11, intensity: 0.40)
					BatBadge(size: 13)
				}
				.frame(width: 20, height: 20)
				.clipShape(Circle())
				.islandFit("compactLeading")
			} compactTrailing: {
				CompactTrailing(state: state)
					.islandFit("compactTrailing")
			} minimal: {
				MinimalView(state: state)
			}
			.keylineTint(tint)
		}
	}
}

// MARK: - Pieces

/// The phase's SF Symbol, in the phase's colour.
private struct PhaseSymbol: View {
	let phase: LiveState.Phase
	var size: CGFloat = 12

	var body: some View {
		Image(systemName: phase.symbol)
			.font(.system(size: size, weight: .semibold))
			.foregroundStyle(BatAura.tint(phase))
			.modifier(SymbolReplaceTransition())
	}
}

/// "42%", rolling as it changes.
private struct PercentText: View {
	let state: LiveState
	var font: Font

	var body: some View {
		Text(state.displayFraction, format: .percent.precision(.fractionLength(0)))
			.font(font)
			.monospacedDigit()
			.modifier(NumericTextTransition(value: state.displayFraction))
			.foregroundStyle(BatAura.tint(state.phase))
			.lineLimit(1)
	}
}

/// The time since the phase began, counted by the system with no pushes.
private struct ElapsedTimer: View {
	let state: LiveState
	var font: Font
	var maxWidth: CGFloat

	var body: some View {
		Text(timerInterval: state.phaseStartedAt...Date.distantFuture, countsDown: false)
			.font(font)
			.monospacedDigit()
			.multilineTextAlignment(.trailing)
			.lineLimit(1)
			.foregroundStyle(BatAura.tint(state.phase))
			.frame(maxWidth: maxWidth, alignment: .trailing)
	}
}

/// The figure on the trailing edge: a percentage when there is one, the
/// result's symbol when the job is over, and the elapsed time otherwise.
private struct TrailingFigure: View {
	let state: LiveState
	var font: Font
	var timerWidth: CGFloat

	var body: some View {
		Group {
			if state.phase == .failed {
				PhaseSymbol(phase: state.phase, size: 17)
			} else if state.showsFraction {
				PercentText(state: state, font: font)
					.fixedSize(horizontal: true, vertical: false)
			} else {
				ElapsedTimer(state: state, font: font, maxWidth: timerWidth)
			}
		}
	}
}

/// Symbol, phase title, stage step and mode on one line.
private struct PhaseRow: View {
	let state: LiveState
	var font: Font
	var symbolSize: CGFloat

	var body: some View {
		HStack(spacing: 4) {
			PhaseSymbol(phase: state.phase, size: symbolSize)
			Text(state.phase.title)
				.font(font.weight(.medium))
				.textCase(.uppercase)
				.foregroundStyle(BatAura.tint(state.phase).opacity(0.95))
				.id(state.phase)
				.modifier(PhaseTextTransition())
			if let step = state.stageStepText {
				Text(step)
					.font(font)
					.monospacedDigit()
					.foregroundStyle(.secondary)
					.modifier(NumericTextTransition(value: Double(state.stageIndex ?? 0)))
			}
			if let mode = state.mode, !mode.isEmpty, state.phase.isActive {
				Text("· \(mode)")
					.font(font)
					.foregroundStyle(.secondary)
			}
		}
		.lineLimit(1)
		.minimumScaleFactor(0.8)
	}
}

/// Signing's stages as a row of segments: done, current (half-lit), to come.
private struct StageBar: View {
	let index: Int
	let count: Int
	let tint: Color
	var height: CGFloat

	var body: some View {
		HStack(spacing: 3) {
			ForEach(1...max(count, 1), id: \.self) { step in
				Capsule()
					.fill(color(for: step))
					.frame(height: height)
			}
		}
	}

	private func color(for step: Int) -> Color {
		if step < index { return tint }
		if step == index { return tint.opacity(0.5) }
		return Color.white.opacity(0.15)
	}
}

/// The bar under the title: measured, stepped, or an empty track.
private struct StatusBar: View {
	let state: LiveState
	var height: CGFloat = 5

	var body: some View {
		let tint = BatAura.tint(state.phase)
		Group {
			if state.showsFraction {
				ProgressView(value: state.displayFraction)
					.progressViewStyle(.linear)
					.tint(tint)
			} else if state.hasStages, let index = state.stageIndex, let count = state.stageCount {
				StageBar(index: index, count: count, tint: tint, height: height)
			} else if state.phase == .failed {
				Capsule()
					.fill(tint.opacity(0.45))
					.frame(height: height)
			} else {
				// Nothing measured: an empty track. The elapsed timer is what
				// moves on a card like this.
				Capsule()
					.fill(Color.white.opacity(0.12))
					.frame(height: height)
			}
		}
		.frame(height: max(height, 4))
	}
}

/// Bytes and rate, the stage, the error; and the queue or run position.
private struct SecondaryRow: View {
	let state: LiveState

	var body: some View {
		HStack(spacing: 6) {
			Text(state.secondaryLine)
				.font(.caption2)
				.monospacedDigit()
				.foregroundStyle(state.phase == .failed ? BatAura.rose.color : Color.secondary)
				.lineLimit(state.phase == .failed ? 2 : 1)
				.minimumScaleFactor(0.8)
				.modifier(NumericTextTransition(value: Double(state.bytesDone ?? 0)))
			Spacer(minLength: 4)
			if state.phase.isActive, let queue = state.queueLine {
				Text(queue)
					.font(.caption2.weight(.semibold))
					.monospacedDigit()
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: true, vertical: false)
			}
		}
	}
}

/// A small ring for a measured fraction.
private struct ProgressRing: View {
	let fraction: Double
	let tint: Color
	var size: CGFloat = 15
	var lineWidth: CGFloat = 2.5

	var body: some View {
		ZStack {
			Circle()
				.stroke(tint.opacity(0.25), lineWidth: lineWidth)
			Circle()
				.trim(from: 0, to: max(min(fraction, 1), 0.001))
				.stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
				.rotationEffect(.degrees(-90))
		}
		.frame(width: size, height: size)
		.padding(lineWidth / 2)
	}
}

/// The compact island's trailing half.
private struct CompactTrailing: View {
	let state: LiveState

	var body: some View {
		let tint = BatAura.tint(state.phase)
		Group {
			if !state.phase.isActive {
				PhaseSymbol(phase: state.phase, size: 14)
			} else if state.showsFraction {
				ProgressRing(fraction: state.displayFraction, tint: tint)
			} else {
				ElapsedTimer(
					state: state,
					font: .system(size: 11, weight: .semibold, design: .rounded),
					maxWidth: 40
				)
			}
		}
	}
}

/// One glyph, for when another activity shares the island.
private struct MinimalView: View {
	let state: LiveState

	var body: some View {
		let tint = BatAura.tint(state.phase)
		if state.showsFraction, state.phase.isActive {
			ZStack {
				ProgressRing(fraction: state.displayFraction, tint: tint, size: 17, lineWidth: 2)
				PhaseSymbol(phase: state.phase, size: 8)
			}
		} else {
			PhaseSymbol(phase: state.phase, size: 13)
		}
	}
}

// MARK: - Lock screen

private struct LockScreenStatusView: View {
	let state: LiveState

	var body: some View {
		VStack(alignment: .leading, spacing: 10) {
			HStack(alignment: .center, spacing: 12) {
				ZStack {
					RoundedRectangle(cornerRadius: 13, style: .continuous)
						.fill(Color.white.opacity(0.07))
					RoundedRectangle(cornerRadius: 13, style: .continuous)
						.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
					BatGlow(phase: state.phase, size: 36, intensity: 0.35)
					BatBadge(size: 23)
				}
				.frame(width: 44, height: 44)

				VStack(alignment: .leading, spacing: 3) {
					Text(state.appName)
						.font(.headline)
						.lineLimit(1)
						.minimumScaleFactor(0.75)
					PhaseRow(state: state, font: .caption, symbolSize: 11)
				}

				Spacer(minLength: 8)

				TrailingFigure(
					state: state,
					font: .system(.title3, design: .rounded).weight(.bold),
					timerWidth: 72
				)
				.layoutPriority(1)
			}

			StatusBar(state: state, height: 6)

			SecondaryRow(state: state)
		}
		.padding(15)
	}
}
