//
//  InstallLogView.swift
//  Feather
//
//  The install log in the expanded drawer, as a timeline: a status node per
//  step joined by a line, the step's name with its detail underneath, and on
//  the right how long it took with the time it started below that.
//
//  Every colour, font and size is a named constant below so the visual spec
//  (drawer v2, points 12–17) can be followed — and changed — in one place.
//  The log follows the appearance: a light panel in light mode, the dark
//  terminal (#0D1117) in dark mode.
//

import SwiftUI
import UIKit

// MARK: - Style

enum InstallLogStyle {
	// Surface: 26 = the panel's 46 less its 20 padding, so the corners are
	// concentric. A light panel in light mode (secondarySystemBackground), the
	// dark terminal only in dark mode.
	static let background = adaptive(0xF2F2F7, 0x0D1117)
	static let cornerRadius: CGFloat = 26
	static let paddingTop: CGFloat = 14
	static let paddingHorizontal: CGFloat = 16
	static let paddingBottom: CGFloat = 8

	/// Secondary text (details, durations, times, the elapsed clock): about
	/// secondaryLabel's brightness in both appearances.
	static let secondary = adaptive(0x6C6C70, 0x9DA7B3)

	// Header
	static let titleFont = Font.system(size: 13, weight: .semibold)
	static let titleColor = adaptive(0x1C1C1E, 0xE6EDF3)
	static let elapsedFont = Font.system(size: 12, weight: .medium, design: .monospaced)
	static let elapsedColor = secondary
	static let copySize: CGFloat = 28
	static let copyFill = adaptive(0x000000, 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.08)
	static let copyGlyph = adaptive(0x6C6C70, 0x7D8590)
	static let copyGlyphFont = Font.system(size: 12, weight: .semibold)
	static let headerSpacing: CGFloat = 8
	static let headerBottom: CGFloat = 10

	// Rows
	static let nameFont = Font.system(size: 13, design: .monospaced)
	static let nameColor = adaptive(0x1C1C1E, 0xE6EDF3)
	static let detailFont = Font.system(size: 11.5, design: .monospaced)
	static let detailColor = secondary
	static let durationFont = Font.system(size: 12, design: .monospaced)
	static let durationColor = secondary
	static let timeFont = Font.system(size: 10.5, design: .monospaced)
	static let timeColor = adaptive(0x8E8E93, 0x8B949E)
	static let lineGap: CGFloat = 3
	static let columnSpacing: CGFloat = 12
	static let rowVerticalPadding: CGFloat = 6
	static let pendingOpacity = 0.38

	// Nodes
	static let nodeSize: CGFloat = 18
	/// The node sits this far below the top of its row's text.
	static let nodeTopOffset: CGFloat = 1
	static let nodeGlyphFont = Font.system(size: 10, weight: .bold)
	static let nodeGlyphColor = adaptive(0xFFFFFF, 0x0D1117)
	static let doneNode = adaptive(0x34C759, 0x3FB950)
	static let runningNode = adaptive(0x0088FF, 0x58A6FF)
	static let runningNodeWidth: CGFloat = 2
	static let pendingNode = adaptive(0xAEAEB2, 0x6E7681)
	static let pendingNodeWidth: CGFloat = 1.5
	static let failedNode = adaptive(0xFF383C, 0xF85149)

	// Connecting line
	static let connectorWidth: CGFloat = 1.5
	static let connectorDone = adaptive(0x34C759, 0x238636)
	static let connectorOther = adaptive(0xD1D1D6, 0x30363D)

	// Highlighted rows
	static let highlightRadius: CGFloat = 12
	static let highlightOutset: CGFloat = 8
	static let runningRowBackground = adaptive(0x0088FF, 0x388BFD, lightAlpha: 0.10, darkAlpha: 0.12)
	static let failedRowBackground = adaptive(0xFF383C, 0xF85149, lightAlpha: 0.10, darkAlpha: 0.12)
	static let failedText = adaptive(0xD70015, 0xFFA198)

	/// A light / dark pair as one colour.
	static func adaptive(_ light: UInt32, _ dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
		Color(UIColor { traits in
			let isDark = traits.userInterfaceStyle == .dark
			let value = isDark ? dark : light
			return UIColor(
				red: CGFloat((value >> 16) & 0xFF) / 255,
				green: CGFloat((value >> 8) & 0xFF) / 255,
				blue: CGFloat(value & 0xFF) / 255,
				alpha: isDark ? darkAlpha : lightAlpha
			)
		})
	}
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

	/// The log as plain text, for the copy button.
	@MainActor
	static func text(for job: InstallJob) -> String {
		var lines: [String] = []
		var heading = String.localized("Install log") + " · " + job.appName
		if let version = job.version, !version.isEmpty { heading += " " + version }
		if let bundleID = job.bundleID { heading += " (\(bundleID))" }
		lines.append(heading)
		for step in job.steps {
			let time = step.startedAt.map { clock.string(from: $0) } ?? "--:--:--"
			let mark: String
			switch step.state {
			case .done: mark = "✓"
			case .running: mark = "…"
			case .failed: mark = "✕"
			case .pending: mark = "·"
			case .skipped: mark = "–"
			}
			let title = step.state == .failed
				? String.localized("%@ failed", arguments: step.kind.title)
				: step.kind.title
			var line = "\(time) \(mark) \(title)"
			if step.state != .pending, step.state != .skipped, let duration = step.duration {
				line += "  " + self.duration(duration)
			}
			lines.append(line)
			if let detail = step.detail, !detail.isEmpty, step.state != .pending {
				lines.append("           " + detail)
			}
		}
		lines.append(elapsed(job.elapsed()))
		return lines.joined(separator: "\n")
	}
}

// MARK: - View

struct InstallLogView: View {
	@ObservedObject var job: InstallJob
	@State private var _copied = false
	@State private var _resetTask: Task<Void, Never>?
	@Environment(\.installDrawerChrome) private var _chrome

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			_header()
			ScrollViewReader { proxy in
				ScrollView(.vertical, showsIndicators: false) {
					VStack(alignment: .leading, spacing: 0) {
						ForEach(Array(job.steps.enumerated()), id: \.element.id) { index, step in
							InstallLogRow(
								step: step,
								previous: index > 0 ? job.steps[index - 1] : nil,
								isLast: index == job.steps.count - 1
							)
							.id(step.id)
						}
					}
					.padding(.bottom, InstallLogStyle.paddingBottom)
				}
				.onAppear { _scroll(proxy, animated: false) }
				.onChange(of: _scrollKey) { _ in _scroll(proxy, animated: true) }
			}
		}
		.padding(.top, InstallLogStyle.paddingTop)
		.padding(.horizontal, InstallLogStyle.paddingHorizontal)
		.background(InstallLogStyle.background)
		.clipShape(RoundedRectangle(cornerRadius: InstallLogStyle.cornerRadius, style: .continuous))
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
		HStack(spacing: InstallLogStyle.headerSpacing) {
			Text(String.localized("Install log"))
				.font(InstallLogStyle.titleFont)
				.foregroundStyle(InstallLogStyle.titleColor)
				.lineLimit(1)
			Spacer(minLength: 8)
			TimelineView(.periodic(from: .now, by: 1)) { context in
				Text(InstallLogFormat.elapsed(job.elapsed(at: context.date)))
					.font(InstallLogStyle.elapsedFont)
					.foregroundStyle(InstallLogStyle.elapsedColor)
					.monospacedDigit()
			}
			Button(action: _copy) {
				Image(systemName: _copied ? "checkmark" : "doc.on.doc")
					.font(InstallLogStyle.copyGlyphFont)
					.foregroundStyle(InstallLogStyle.copyGlyph)
					.frame(width: InstallLogStyle.copySize, height: InstallLogStyle.copySize)
					.background(Circle().fill(InstallLogStyle.copyFill))
					.contentShape(Circle())
			}
			.buttonStyle(.plain)
			.accessibilityLabel(Text(String.localized("Copy log")))
		}
		.padding(.bottom, InstallLogStyle.headerBottom)
	}

	private func _copy() {
		UIPasteboard.general.string = InstallLogFormat.text(for: job)
		UINotificationFeedbackGenerator().notificationOccurred(.success)
		let message = String.localized("Full log copied")
		// The toast sits at the top of the screen, in the drawer's container.
		_chrome?.showToast(message)
		UIAccessibility.post(notification: .announcement, argument: message)
		withAnimation(.easeInOut(duration: 0.2)) { _copied = true }
		_resetTask?.cancel()
		_resetTask = Task { @MainActor in
			try? await Task.sleep(nanoseconds: 1_500_000_000)
			guard !Task.isCancelled else { return }
			withAnimation(.easeInOut(duration: 0.2)) { _copied = false }
		}
	}
}

// MARK: - Row

private struct InstallLogRow: View {
	let step: InstallStep
	/// The row above, whose state colours the line coming down into this node.
	let previous: InstallStep?
	let isLast: Bool

	var body: some View {
		HStack(alignment: .top, spacing: InstallLogStyle.columnSpacing) {
			InstallLogNode(state: step.state)
				.padding(.top, InstallLogStyle.nodeTopOffset)

			VStack(alignment: .leading, spacing: InstallLogStyle.lineGap) {
				_title()
				if let detail = step.detail, !detail.isEmpty, step.state != .pending {
					Text(detail)
						.font(InstallLogStyle.detailFont)
						.foregroundStyle(step.state == .failed ? InstallLogStyle.failedText : InstallLogStyle.detailColor)
						.fixedSize(horizontal: false, vertical: true)
				}
			}
			.frame(maxWidth: .infinity, alignment: .leading)

			_times()
		}
		.padding(.vertical, InstallLogStyle.rowVerticalPadding)
		.background(alignment: .topLeading) { _connectors() }
		.padding(.horizontal, InstallLogStyle.highlightOutset)
		.background(
			RoundedRectangle(cornerRadius: InstallLogStyle.highlightRadius, style: .continuous)
				.fill(_rowBackground)
		)
		.padding(.horizontal, -InstallLogStyle.highlightOutset)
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

	private static func _connectorColor(after step: InstallStep) -> Color {
		step.state == .done ? InstallLogStyle.connectorDone : InstallLogStyle.connectorOther
	}

	/// The line into this node from the row above, and out of it to the row
	/// below. None above the first row, none below the last.
	@ViewBuilder
	private func _connectors() -> some View {
		VStack(spacing: 0) {
			Rectangle()
				.fill(previous.map(Self._connectorColor(after:)) ?? .clear)
				.frame(width: InstallLogStyle.connectorWidth,
					   height: InstallLogStyle.rowVerticalPadding + InstallLogStyle.nodeTopOffset)
			Color.clear.frame(width: InstallLogStyle.connectorWidth, height: InstallLogStyle.nodeSize)
			Rectangle()
				.fill(isLast ? .clear : Self._connectorColor(after: step))
				.frame(width: InstallLogStyle.connectorWidth)
				.frame(maxHeight: .infinity)
		}
		.frame(width: InstallLogStyle.nodeSize)
		.frame(maxHeight: .infinity, alignment: .top)
		.accessibilityHidden(true)
	}

	@ViewBuilder
	private func _title() -> some View {
		// Long names wrap rather than being cut ("读取证书和描述文件").
		switch step.state {
		case .failed:
			Text(String.localized("%@ failed", arguments: step.kind.title))
				.font(InstallLogStyle.nameFont)
				.foregroundStyle(InstallLogStyle.failedText)
				.fixedSize(horizontal: false, vertical: true)
		default:
			Text(step.kind.title)
				.font(InstallLogStyle.nameFont)
				.foregroundStyle(InstallLogStyle.nameColor)
				.fixedSize(horizontal: false, vertical: true)
		}
	}

	@ViewBuilder
	private func _times() -> some View {
		VStack(alignment: .trailing, spacing: InstallLogStyle.lineGap) {
			_duration()
				.font(InstallLogStyle.durationFont)
				.foregroundStyle(InstallLogStyle.durationColor)
				.monospacedDigit()
			if step.state != .pending, step.state != .skipped, let started = step.startedAt {
				Text(InstallLogFormat.clock.string(from: started))
					.font(InstallLogStyle.timeFont)
					.foregroundStyle(InstallLogStyle.timeColor)
					.monospacedDigit()
			}
		}
		.fixedSize()
	}

	@ViewBuilder
	private func _duration() -> some View {
		if step.state == .running, step.startedAt != nil {
			TimelineView(.periodic(from: .now, by: 0.1)) { _ in
				Text(InstallLogFormat.duration(step.duration ?? 0))
			}
		} else if step.state == .done || step.state == .failed, let duration = step.duration {
			Text(InstallLogFormat.duration(duration))
		}
	}
}

// MARK: - Nodes

private struct InstallLogNode: View {
	let state: InstallStep.State

	var body: some View {
		ZStack {
			switch state {
			case .done:
				Circle().fill(InstallLogStyle.doneNode)
				Image(systemName: "checkmark")
					.font(InstallLogStyle.nodeGlyphFont)
					.foregroundStyle(InstallLogStyle.nodeGlyphColor)
			case .failed:
				Circle().fill(InstallLogStyle.failedNode)
				Image(systemName: "xmark")
					.font(InstallLogStyle.nodeGlyphFont)
					.foregroundStyle(InstallLogStyle.nodeGlyphColor)
			case .running:
				InstallLogSpinner()
			case .pending, .skipped:
				Circle()
					.strokeBorder(InstallLogStyle.pendingNode, lineWidth: InstallLogStyle.pendingNodeWidth)
			}
		}
		.frame(width: InstallLogStyle.nodeSize, height: InstallLogStyle.nodeSize)
		.accessibilityHidden(true)
	}
}

/// A ring with a quarter missing, turning.
private struct InstallLogSpinner: View {
	@State private var _turning = false

	var body: some View {
		Circle()
			.trim(from: 0, to: 0.75)
			.stroke(InstallLogStyle.runningNode, style: StrokeStyle(lineWidth: InstallLogStyle.runningNodeWidth, lineCap: .round))
			.padding(InstallLogStyle.runningNodeWidth / 2)
			.rotationEffect(.degrees(_turning ? 360 : 0))
			.animation(.linear(duration: 1).repeatForever(autoreverses: false), value: _turning)
			.onAppear { _turning = true }
	}
}
