//
//  InstallLogView.swift
//  Feather
//
//  The terminal-style log under the install drawer: one row per step, with
//  the time it started, a status glyph, its name and how long it took, and a
//  secondary line for detail (a size, a certificate, a failure reason).
//
//  Every colour, font and size is a named constant below so the visual spec
//  can be followed (and changed) in one place. The terminal is dark in both
//  appearances, as in the spec.
//

import SwiftUI

// MARK: - Style

enum InstallLogStyle {
	// Surface
	static let background = Color(rgb: 0x0D1117)
	static let cornerRadius: CGFloat = 16
	static let hairline = Color.white.opacity(0.08)

	// Text
	static let text = Color(rgb: 0xC9D1D9)
	static let runningText = Color.white
	static let time = Color(rgb: 0x6E7681)
	static let duration = Color(rgb: 0x6E7681)
	static let header = Color(rgb: 0x8B949E)
	static let detail = Color(rgb: 0x8B949E)
	static let failedText = Color(rgb: 0xFFA198)

	// Glyphs
	static let doneGlyphColor = Color(rgb: 0x3FB950)
	static let runningGlyphColor = Color(rgb: 0x58A6FF)
	static let failedGlyphColor = Color(rgb: 0xF85149)
	static let doneGlyph = "✓"
	static let runningGlyph = "◐"
	static let failedGlyph = "×"
	static let pendingGlyph = "·"
	static let skippedGlyph = "–"
	static let pendingTime = "--:--:--"
	static let pendingOpacity = 0.4

	// Row highlights
	static let runningRowBackground = Color(rgb: 0x58A6FF).opacity(0.10)
	static let failedRowBackground = Color(rgb: 0xF85149).opacity(0.12)

	// Window dots
	static let dotRed = Color(rgb: 0xF85149)
	static let dotYellow = Color(rgb: 0xD29922)
	static let dotGreen = Color(rgb: 0x3FB950)
	static let dotSize: CGFloat = 9

	// Fonts
	static let rowFont = Font.system(size: 12.5, design: .monospaced)
	static let glyphFont = Font.system(size: 12.5, weight: .bold, design: .monospaced)
	static let detailFont = Font.system(size: 11.5, design: .monospaced)
	static let headerFont = Font.system(size: 11, design: .monospaced)

	// Metrics
	static let timeColumnWidth: CGFloat = 62
	static let glyphColumnWidth: CGFloat = 16
	static let columnSpacing: CGFloat = 6
	static let rowHorizontalPadding: CGFloat = 12
	static let rowVerticalPadding: CGFloat = 5
	static let rowMinHeight: CGFloat = 24
	/// Where the detail line starts: under the step name.
	static var detailLeading: CGFloat {
		rowHorizontalPadding + timeColumnWidth + glyphColumnWidth + columnSpacing * 2
	}
	static let cursorSize = CGSize(width: 7, height: 13)
}

extension Color {
	/// A colour from a 0xRRGGBB literal.
	init(rgb: UInt32, opacity: Double = 1) {
		self.init(
			.sRGB,
			red: Double((rgb >> 16) & 0xFF) / 255,
			green: Double((rgb >> 8) & 0xFF) / 255,
			blue: Double(rgb & 0xFF) / 255,
			opacity: opacity
		)
	}
}

// MARK: - Formatting

enum InstallLogFormat {
	static let clock: DateFormatter = {
		let formatter = DateFormatter()
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.dateFormat = "HH:mm:ss"
		return formatter
	}()

	/// "8.1s"
	static func duration(_ seconds: TimeInterval) -> String {
		String(format: "%.1fs", max(0, seconds))
	}

	/// "00:27"
	static func elapsed(_ seconds: TimeInterval) -> String {
		let total = Int(max(0, seconds))
		return String(format: "%02d:%02d", total / 60, total % 60)
	}
}

// MARK: - View

struct InstallLogView: View {
	@ObservedObject var job: InstallJob

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			_header()
			ScrollViewReader { proxy in
				ScrollView(.vertical, showsIndicators: false) {
					VStack(alignment: .leading, spacing: 0) {
						ForEach(job.steps) { step in
							InstallLogRow(step: step, job: job)
								.id(step.id)
						}
					}
					.padding(.bottom, 12)
				}
				.onAppear { _scroll(proxy, animated: false) }
				.onChange(of: _scrollKey) { _ in _scroll(proxy, animated: true) }
			}
		}
		.padding(.top, 10)
		.background(InstallLogStyle.background)
		.clipShape(RoundedRectangle(cornerRadius: InstallLogStyle.cornerRadius, style: .continuous))
		.overlay(
			RoundedRectangle(cornerRadius: InstallLogStyle.cornerRadius, style: .continuous)
				.strokeBorder(InstallLogStyle.hairline, lineWidth: 0.5)
		)
		.environment(\.colorScheme, .dark)
		.accessibilityElement(children: .contain)
		.accessibilityLabel(Text(String.localized("Install log")))
	}

	/// Changes whenever the newest line does.
	private var _scrollKey: String {
		let current = job.currentStep
		return "\(current?.id ?? "")|\(current?.detail ?? "")|\(job.isFinished)"
	}

	private func _scroll(_ proxy: ScrollViewProxy, animated: Bool) {
		guard let target = job.currentStep?.id ?? job.steps.last?.id else { return }
		if animated {
			withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(target, anchor: .center) }
		} else {
			proxy.scrollTo(target, anchor: .center)
		}
	}

	@ViewBuilder
	private func _header() -> some View {
		HStack(spacing: 6) {
			Circle().fill(InstallLogStyle.dotRed).frame(width: InstallLogStyle.dotSize, height: InstallLogStyle.dotSize)
			Circle().fill(InstallLogStyle.dotYellow).frame(width: InstallLogStyle.dotSize, height: InstallLogStyle.dotSize)
			Circle().fill(InstallLogStyle.dotGreen).frame(width: InstallLogStyle.dotSize, height: InstallLogStyle.dotSize)
			Text(String.localized("Install log · %@", arguments: job.appName))
				.lineLimit(1)
				.padding(.leading, 6)
			Spacer(minLength: 8)
			TimelineView(.periodic(from: .now, by: 1)) { context in
				Text(InstallLogFormat.elapsed(job.elapsed(at: context.date)))
					.monospacedDigit()
			}
		}
		.font(InstallLogStyle.headerFont)
		.foregroundStyle(InstallLogStyle.header)
		.padding(.horizontal, InstallLogStyle.rowHorizontalPadding)
		.padding(.bottom, 8)
		.overlay(alignment: .bottom) {
			Rectangle().fill(InstallLogStyle.hairline).frame(height: 0.5)
		}
		.padding(.bottom, 6)
	}
}

// MARK: - Row

private struct InstallLogRow: View {
	let step: InstallStep
	@ObservedObject var job: InstallJob

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			HStack(alignment: .center, spacing: InstallLogStyle.columnSpacing) {
				Text(step.startedAt.map { InstallLogFormat.clock.string(from: $0) } ?? InstallLogStyle.pendingTime)
					.foregroundStyle(InstallLogStyle.time)
					.frame(width: InstallLogStyle.timeColumnWidth, alignment: .leading)
				_glyph()
					.frame(width: InstallLogStyle.glyphColumnWidth)
				_title()
					.frame(maxWidth: .infinity, alignment: .leading)
				_duration()
			}
			.font(InstallLogStyle.rowFont)
			.padding(.horizontal, InstallLogStyle.rowHorizontalPadding)
			.padding(.vertical, InstallLogStyle.rowVerticalPadding)
			.frame(minHeight: InstallLogStyle.rowMinHeight)
			.background(_rowBackground)

			if let detail = step.detail, !detail.isEmpty, step.state != .pending {
				Text(detail)
					.font(InstallLogStyle.detailFont)
					.foregroundStyle(step.state == .failed ? InstallLogStyle.failedText : InstallLogStyle.detail)
					.fixedSize(horizontal: false, vertical: true)
					.padding(.leading, InstallLogStyle.detailLeading)
					.padding(.trailing, InstallLogStyle.rowHorizontalPadding)
					.padding(.top, -2)
					.padding(.bottom, 3)
			}
		}
		.opacity(step.state == .pending || step.state == .skipped ? InstallLogStyle.pendingOpacity : 1)
		.accessibilityElement(children: .combine)
	}

	private var _rowBackground: Color {
		switch step.state {
		case .running: return InstallLogStyle.runningRowBackground
		case .failed: return InstallLogStyle.failedRowBackground
		default: return .clear
		}
	}

	@ViewBuilder
	private func _glyph() -> some View {
		switch step.state {
		case .done:
			Text(InstallLogStyle.doneGlyph).font(InstallLogStyle.glyphFont).foregroundStyle(InstallLogStyle.doneGlyphColor)
		case .running:
			InstallLogSpinner()
		case .failed:
			Text(InstallLogStyle.failedGlyph).font(InstallLogStyle.glyphFont).foregroundStyle(InstallLogStyle.failedGlyphColor)
		case .pending:
			Text(InstallLogStyle.pendingGlyph).font(InstallLogStyle.glyphFont).foregroundStyle(InstallLogStyle.text)
		case .skipped:
			Text(InstallLogStyle.skippedGlyph).font(InstallLogStyle.glyphFont).foregroundStyle(InstallLogStyle.text)
		}
	}

	@ViewBuilder
	private func _title() -> some View {
		switch step.state {
		case .running:
			HStack(spacing: 4) {
				Text(step.kind.runningTitle)
					.foregroundStyle(InstallLogStyle.runningText)
					.lineLimit(1)
				InstallLogCursor()
			}
		case .failed:
			Text(String.localized("%@ failed", arguments: step.kind.title))
				.foregroundStyle(InstallLogStyle.failedText)
				.lineLimit(1)
		default:
			Text(step.kind.title)
				.foregroundStyle(InstallLogStyle.text)
				.lineLimit(1)
		}
	}

	@ViewBuilder
	private func _duration() -> some View {
		if step.state == .running, step.startedAt != nil {
			TimelineView(.periodic(from: .now, by: 0.1)) { _ in
				Text(InstallLogFormat.duration(step.duration ?? 0))
					.monospacedDigit()
					.foregroundStyle(InstallLogStyle.duration)
			}
		} else if step.state == .done || step.state == .failed, let duration = step.duration {
			Text(InstallLogFormat.duration(duration))
				.monospacedDigit()
				.foregroundStyle(InstallLogStyle.duration)
		}
	}
}

// MARK: - Animated bits

private struct InstallLogSpinner: View {
	@State private var _turning = false

	var body: some View {
		Text(InstallLogStyle.runningGlyph)
			.font(InstallLogStyle.glyphFont)
			.foregroundStyle(InstallLogStyle.runningGlyphColor)
			.rotationEffect(.degrees(_turning ? 360 : 0))
			.animation(.linear(duration: 1).repeatForever(autoreverses: false), value: _turning)
			.onAppear { _turning = true }
	}
}

private struct InstallLogCursor: View {
	@State private var _visible = true

	var body: some View {
		Rectangle()
			.fill(InstallLogStyle.runningGlyphColor)
			.frame(width: InstallLogStyle.cursorSize.width, height: InstallLogStyle.cursorSize.height)
			.opacity(_visible ? 1 : 0)
			.animation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true), value: _visible)
			.onAppear { _visible = false }
	}
}
