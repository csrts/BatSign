//
//  DownloadHeaderView.swift
//  Feather
//
//  Created by samara on 16.05.2025.
//
//  The top download banner (design A): a floating glass card laid over the
//  app from `FeatherApp` with `.overlay(alignment: .top)`, so it never pushes
//  the page down.
//
//  - One card for the first transfer; each further one shows as a glass edge
//    under it (at most two) plus "N more". Tap to expand into a list, tap or
//    swipe up to fold it again.
//  - Swipe the card up (> 30 pt) to shrink it into a small pill under the
//    Dynamic Island; tap the pill to bring the card back.
//  - Completed: green check badge, "Added to Library · Signing", success
//    haptic; the manager drops it after `DownloadManager.completedLinger`.
//  - Failed (resumable): danger colour, bar stops, "{reason} · N MB downloaded,
//    can resume" and a "Continue" capsule that calls `DownloadManager.resume`.
//
//  Values (sizes, radii, colours, timings) follow
//  notes/specs/design-A-download-banner.md and its HTML mock.
//

import SwiftUI
import CoreData
import NimbleExtensions

// MARK: - Banner

struct DownloadHeaderView: View {
	@ObservedObject var downloadManager: DownloadManager

	/// Folded into the pill under the Dynamic Island.
	@State private var _isCollapsed = false
	/// The stack opened into a list of every transfer.
	@State private var _isExpanded = false
	/// Live vertical drag (only upward movement is followed).
	@State private var _dragOffset: CGFloat = 0
	/// Completed transfers already celebrated with a haptic.
	@State private var _celebrated: Set<String> = []

	private static let appear = Animation.spring(response: 0.4, dampingFraction: 0.85)
	/// How far up a swipe must travel to fold the card.
	private static let swipeThreshold: CGFloat = 30
	/// The list shows at most this many rows before it scrolls.
	private static let maxListRows = 4
	/// One list row: 40 pt icon + 10 pt gap + 5 pt bar, and the 12 pt spacing.
	private static let listRowHeight: CGFloat = 55
	private static let listRowSpacing: CGFloat = 12

	var body: some View {
		let items = downloadManager.bannerDownloads

		VStack(spacing: 0) {
			if let first = items.first {
				if _isCollapsed {
					DownloadBannerPill(download: first)
						.onTapGesture {
							withAnimation(Self.appear) { _isCollapsed = false }
						}
						.transition(.move(edge: .top).combined(with: .opacity))
				} else if _isExpanded, items.count > 1 {
					_list(items)
						.transition(.opacity)
				} else {
					_stack(first, remaining: items.count - 1)
						.transition(.move(edge: .top).combined(with: .opacity))
				}
			}
		}
		.frame(maxWidth: .infinity)
		.padding(.horizontal, 10)
		.padding(.top, 4)
		.animation(Self.appear, value: items.map(\.id))
		.animation(Self.appear, value: _isCollapsed)
		.animation(Self.appear, value: _isExpanded)
		.onChange(of: items.isEmpty) { isEmpty in
			guard isEmpty else { return }
			_isCollapsed = false
			_isExpanded = false
			_celebrated.removeAll()
		}
		.onChange(of: items.count) { count in
			if count < 2 { _isExpanded = false }
		}
		.onChange(of: _completedIDs(items)) { ids in
			// One success haptic per finished transfer.
			let fresh = Set(ids).subtracting(_celebrated)
			guard !fresh.isEmpty else { return }
			_celebrated.formUnion(fresh)
			BSHaptics.success()
		}
	}

	private func _completedIDs(_ items: [Download]) -> [String] {
		items.filter { $0.state.isCompleted }.map(\.id)
	}

	// MARK: Collapsed stack

	@ViewBuilder
	private func _stack(_ first: Download, remaining: Int) -> some View {
		let peeks = min(max(remaining, 0), 2)

		VStack(spacing: 6) {
			DownloadBannerRow(
				download: first,
				onCancel: { downloadManager.cancelDownload(first) },
				onResume: { downloadManager.resume(first) }
			)
			// "N more" lives on the card itself, on a small row under the bar,
			// so it can never sit on top of the page behind the banner.
			if remaining > 0 {
				HStack(spacing: 3) {
					Spacer(minLength: 0)
					Text(String.localized("%lld more", arguments: remaining))
						.font(.caption.weight(.semibold))
					Image(systemName: "chevron.down")
						.font(.system(size: 9, weight: .bold))
				}
				.foregroundStyle(.secondary)
				.transition(.opacity)
			}
		}
		.padding(12)
		.frame(maxWidth: .infinity)
		.modifier(_BannerSurface(cornerRadius: 24))
		.modifier(_BannerShadow())
		// The cards behind: a 14 pt glass edge per extra transfer, each 12 pt
		// narrower per side. Drawn back to front, behind the card.
		.background(alignment: .bottom) {
			ZStack(alignment: .bottom) {
				ForEach((0..<peeks).reversed(), id: \.self) { index in
					_StackEdge(depth: index)
				}
			}
		}
		.contentShape(Rectangle())
		.onTapGesture {
			guard remaining > 0 else { return }
			withAnimation(Self.appear) { _isExpanded = true }
		}
		.modifier(_RemoveMenu(enabled: first.state.isFailed) {
			downloadManager.cancelDownload(first)
		})
		.offset(y: _dragOffset)
		.gesture(_swipeUp { withAnimation(Self.appear) { _isCollapsed = true } })
		.accessibilityElement(children: .contain)
		.accessibilityAction(named: Text(String.localized("Minimize"))) {
			withAnimation(Self.appear) { _isCollapsed = true }
		}
	}

	// MARK: Expanded list

	@ViewBuilder
	private func _list(_ items: [Download]) -> some View {
		let rows = VStack(spacing: Self.listRowSpacing) {
			ForEach(items, id: \.id) { download in
				DownloadBannerRow(
					download: download,
					onCancel: { downloadManager.cancelDownload(download) },
					onResume: { downloadManager.resume(download) }
				)
			}
		}

		Group {
			if items.count > Self.maxListRows {
				ScrollView(.vertical, showsIndicators: false) { rows }
					.frame(height: CGFloat(Self.maxListRows) * (Self.listRowHeight + Self.listRowSpacing) - Self.listRowSpacing)
			} else {
				rows
			}
		}
		.padding(12)
		.frame(maxWidth: .infinity)
		.modifier(_BannerSurface(cornerRadius: 24))
		.modifier(_BannerShadow())
		.contentShape(Rectangle())
		.onTapGesture {
			withAnimation(Self.appear) { _isExpanded = false }
		}
		.offset(y: _dragOffset)
		.gesture(_swipeUp { withAnimation(Self.appear) { _isExpanded = false } })
	}

	// MARK: Gesture

	/// Follows an upward drag a little (rubber-banded) and runs `action` when it
	/// ends beyond the threshold. Taps on the buttons inside are unaffected:
	/// the drag needs 10 pt of movement to begin.
	private func _swipeUp(_ action: @escaping () -> Void) -> some Gesture {
		DragGesture(minimumDistance: 10)
			.onChanged { value in
				_dragOffset = min(0, value.translation.height) * 0.5
			}
			.onEnded { value in
				let passed = value.translation.height < -Self.swipeThreshold
					|| value.predictedEndTranslation.height < -Self.swipeThreshold * 3
				withAnimation(Self.appear) { _dragOffset = 0 }
				if passed { action() }
			}
	}
}

// MARK: - Shadow

/// A long-press "Remove" for a failed transfer (whose cancel button is
/// replaced by "Continue"). Attached only when there is something to remove,
/// so a running download's card has no empty context menu.
private struct _RemoveMenu: ViewModifier {
	let enabled: Bool
	let onRemove: () -> Void

	@ViewBuilder
	func body(content: Content) -> some View {
		if enabled {
			content.contextMenu {
				Button(role: .destructive, action: onRemove) {
					Label(String.localized("Remove"), systemImage: "trash")
				}
			}
		} else {
			content
		}
	}
}

/// black 14 %, y 8, blur 28. Always on: the banner's surface is near-opaque
/// rather than the system glass, so nothing else lifts it off the page.
private struct _BannerShadow: ViewModifier {
	func body(content: Content) -> some View {
		content.shadow(color: .black.opacity(0.14), radius: 14, x: 0, y: 8)
	}
}

/// The banner's surface: a thick material under a 94 % system-background
/// fill, with a hairline. The banner floats over the page title and the
/// toolbar, and the system glass let them read straight through it; this
/// leaves only a faint hint of what is behind, so the card's own text is
/// always the legible thing.
private struct _BannerSurface<S: InsettableShape>: ViewModifier {
	let shape: S
	/// Extra darkening for the stacked edges, so each one reads as a card
	/// further back without becoming see-through.
	var recede: Double = 0

	func body(content: Content) -> some View {
		content
			.background {
				shape
					.fill(Color(uiColor: .systemBackground).opacity(0.94))
					.overlay {
						if recede > 0 {
							shape.fill(Color.primary.opacity(recede))
						}
					}
					.background(.thickMaterial, in: shape)
			}
			.overlay {
				shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
			}
	}
}

extension _BannerSurface where S == RoundedRectangle {
	init(cornerRadius: CGFloat, recede: Double = 0) {
		self.init(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), recede: recede)
	}
}

/// One glass edge peeking out under the card: 14 pt visible, inset 12 pt per
/// side per level, rounded at the bottom only (the top is masked off).
private struct _StackEdge: View {
	let depth: Int

	var body: some View {
		let visible: CGFloat = 14
		// Taller than what shows, so the top corners sit hidden under the card
		// (or the edge in front); the mask keeps only the bottom strip.
		Color.clear
			.frame(height: 36)
			.modifier(_BannerSurface(cornerRadius: 18, recede: depth == 0 ? 0.03 : 0.06))
			.mask(alignment: .bottom) {
				Rectangle().frame(height: visible + (depth > 0 ? 8 : 0))
			}
			.padding(.horizontal, 12 * CGFloat(depth + 1))
			.offset(y: visible * CGFloat(depth + 1))
			.allowsHitTesting(false)
			.accessibilityHidden(true)
	}
}

// MARK: - Row

/// One transfer: icon, name, status line, percentage, cancel / continue, bar.
struct DownloadBannerRow: View {
	@ObservedObject var download: Download
	var onCancel: () -> Void
	var onResume: () -> Void

	/// The status line as last drawn, and when; see `_refreshSubtitle`.
	@State private var _subtitleShown: String?
	@State private var _subtitleStamp: Date = .distantPast
	@State private var _subtitlePending: Task<Void, Never>?
	/// At most two status-line updates a second while downloading.
	private static let subtitleInterval: TimeInterval = 0.5

	private enum Phase: Equatable {
		case downloading
		case waiting
		case retrying
		case unpacking
		case completed(signing: Bool)
		case failed(reason: String, bytes: Int64, canResume: Bool)
	}

	private var _phase: Phase {
		switch download.state {
		case .completed(let signing):
			return .completed(signing: signing)
		case .failed(let reason, let bytes, let canResume):
			return .failed(reason: reason, bytes: bytes, canResume: canResume)
		case .waitingForNetwork:
			return .waiting
		case .retrying:
			return .retrying
		case .downloading:
			return download.onlyArchiving || download.hasFinishedTransferring ? .unpacking : .downloading
		}
	}

	private var _fraction: Double {
		if case .unpacking = _phase { return download.unpackageProgress }
		return download.transferProgress
	}

	/// Whether the fraction means anything: a transfer with no known size has
	/// none to show, and "0%" on a moving download is the one thing not to say.
	private var _fractionKnown: Bool {
		if case .unpacking = _phase { return true }
		return download.onlyArchiving || download.expectedBytes > 0
	}

	private var _percent: Int {
		Int((min(max(_fraction, 0), 1) * 100).rounded(.down))
	}

	var body: some View {
		VStack(spacing: 10) {
			HStack(spacing: 10) {
				DownloadBannerIcon(download: download, size: 40)
					.overlay(alignment: .bottomTrailing) {
						if case .completed = _phase {
							_CheckBadge()
								.offset(x: 4, y: 4)
								.transition(.scale.combined(with: .opacity))
						}
					}

				VStack(alignment: .leading, spacing: 1) {
					Text(_title)
						.font(.subheadline.weight(.semibold))
						.lineLimit(1)
						.truncationMode(.middle)
					// No content transition: the size / speed / ETA line changes
					// in place, at most twice a second (see `_refreshSubtitle`).
					Text(_subtitleShown ?? _subtitle)
						.font(.caption.monospacedDigit())
						.foregroundStyle(_subtitleColor)
						.lineLimit(1)
						.contentTransition(.identity)
						.transaction { $0.animation = nil }
				}
				.frame(maxWidth: .infinity, alignment: .leading)

				_trailing
			}

			switch _phase {
			case .completed:
				EmptyView()
			case .failed:
				DownloadBannerProgressBar(fraction: _fraction, tint: BS.danger, sweeps: false)
			case .waiting, .retrying:
				DownloadBannerProgressBar(fraction: _fraction, tint: BS.accent, sweeps: false)
			default:
				DownloadBannerProgressBar(fraction: _fraction, tint: BS.accent, sweeps: true)
			}
		}
		// Only the phase changes (the "done" badge) animate the row; the bar
		// and the percentage animate themselves, and the text does not.
		.animation(.spring(response: 0.4, dampingFraction: 0.85), value: _phase)
		.accessibilityElement(children: .combine)
		.onAppear {
			_subtitleShown = _subtitle
			_subtitleStamp = Date()
		}
		.onChange(of: _subtitle) { value in
			_refreshSubtitle(value)
		}
		.onDisappear {
			_subtitlePending?.cancel()
			_subtitlePending = nil
		}
	}

	/// The status line, throttled while bytes are moving: every progress tick
	/// changes it, and redrawing it that often makes the numbers flicker. Any
	/// other phase change is shown at once; a throttled update is never lost,
	/// only delayed to the next half second.
	private func _refreshSubtitle(_ value: String) {
		_subtitlePending?.cancel()
		_subtitlePending = nil
		let elapsed = Date().timeIntervalSince(_subtitleStamp)
		guard _phase == .downloading, elapsed < Self.subtitleInterval else {
			_subtitleShown = value
			_subtitleStamp = Date()
			return
		}
		let wait = Self.subtitleInterval - elapsed
		_subtitlePending = Task { @MainActor in
			try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
			guard !Task.isCancelled else { return }
			_subtitleShown = _subtitle
			_subtitleStamp = Date()
		}
	}

	// MARK: Text

	private var _title: String {
		if let name = download.displayName, !name.isEmpty { return name }
		return download.fileName
	}

	private var _subtitle: String {
		switch _phase {
		case .unpacking:
			return .localized("Unpacking…")
		case .waiting:
			return .localized("Waiting for network…")
		case .retrying:
			return .localized("Reconnecting…")
		case .completed(let signing):
			return signing
				? .localized("Added to Library · Signing")
				: .localized("Added to Library")
		case .failed(let reason, let bytes, let canResume):
			guard canResume else { return reason }
			guard bytes > 0 else { return .localized("%@ · can resume", arguments: reason) }
			return .localized(
				"%@ · %@ downloaded, can resume",
				arguments: reason, Download.byteFormatter.string(fromByteCount: bytes)
			)
		case .downloading:
			let done = download.bytesDownloaded
			let total = download.expectedBytes
			guard total > 0 || done > 0 else { return .localized("Connecting…") }
			var parts: [String] = [
				total > 0
					? DownloadBannerFormat.sizes(done: done, total: total)
					: Download.byteFormatter.string(fromByteCount: done)
			]
			if download.rateIsCurrent, download.bytesPerSecond > 1024 {
				parts.append(DownloadBannerFormat.speed(download.bytesPerSecond))
				if let eta = download.etaSeconds, eta >= 0.5 {
					parts.append(DownloadBannerFormat.eta(eta))
				}
			}
			return parts.joined(separator: " · ")
		}
	}

	private var _subtitleColor: Color {
		switch _phase {
		case .completed: return BS.success
		case .failed: return BS.danger
		default: return .secondary
		}
	}

	// MARK: Trailing controls

	@ViewBuilder
	private var _trailing: some View {
		switch _phase {
		case .completed:
			EmptyView()
		case .failed(_, _, let canResume):
			if canResume {
				Button(action: onResume) {
					Text(String.localized("Continue"))
						.font(.system(size: 14, weight: .semibold))
						.foregroundStyle(BS.onAccent)
						.padding(.horizontal, 14)
						.frame(minHeight: 32)
						.background(Capsule().fill(BS.accent))
						.contentShape(Capsule())
				}
				.buttonStyle(.plain)
			} else {
				_cancelButton
			}
		default:
			HStack(spacing: 10) {
				if _fractionKnown {
					Text(verbatim: "\(_percent)%")
						.font(.subheadline.weight(.semibold).monospacedDigit())
						.foregroundStyle(BS.accent)
						.contentTransition(.numericText())
						.animation(.easeOut(duration: 0.18), value: _percent)
				}
				_cancelButton
			}
		}
	}

	private var _cancelButton: some View {
		Button(action: onCancel) {
			Image(systemName: "xmark")
				.font(.system(size: 12, weight: .bold))
				.foregroundStyle(.secondary)
				.frame(width: 28, height: 28)
				.background(Circle().fill(BS.chipFill))
				// 44 pt hit target around the 28 pt circle.
				.frame(width: 44, height: 44)
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		// Pull the oversized hit area back so the circle sits where the
		// design puts it.
		.padding(.horizontal, -8)
		.padding(.vertical, -8)
		.accessibilityLabel(String.localized("Cancel download"))
	}
}

/// The 18 pt green "done" badge on the icon's corner.
private struct _CheckBadge: View {
	var body: some View {
		Circle()
			.fill(BS.success)
			.frame(width: 18, height: 18)
			.overlay(
				Image(systemName: "checkmark")
					.font(.system(size: 9, weight: .bold))
					.foregroundStyle(.white)
			)
			.overlay(Circle().strokeBorder(Color(uiColor: .systemBackground), lineWidth: 2))
	}
}

// MARK: - Pill

/// The folded banner: icon 20 + percentage, 32 pt tall, under the island.
struct DownloadBannerPill: View {
	@ObservedObject var download: Download

	var body: some View {
		HStack(spacing: 6) {
			DownloadBannerIcon(download: download, size: 20)
			_label
		}
		.padding(.leading, 6)
		.padding(.trailing, 12)
		.frame(height: 32)
		.modifier(_BannerSurface(shape: Capsule()))
		.modifier(_BannerShadow())
		.contentShape(Capsule())
		.accessibilityElement(children: .combine)
		.accessibilityAddTraits(.isButton)
		.accessibilityHint(String.localized("Show downloads"))
	}

	@ViewBuilder
	private var _label: some View {
		switch download.state {
		case .completed:
			Image(systemName: "checkmark.circle.fill")
				.font(.system(size: 14, weight: .semibold))
				.foregroundStyle(BS.success)
		case .failed:
			Image(systemName: "exclamationmark.circle.fill")
				.font(.system(size: 14, weight: .semibold))
				.foregroundStyle(BS.danger)
		default:
			let fraction = download.hasFinishedTransferring || download.onlyArchiving
				? download.unpackageProgress
				: download.transferProgress
			let percent = Int((min(max(fraction, 0), 1) * 100).rounded(.down))
			Text(verbatim: "\(percent)%")
				.font(.footnote.weight(.semibold).monospacedDigit())
				.foregroundStyle(BS.accent)
				.contentTransition(.numericText())
				.animation(.linear(duration: 0.2), value: percent)
		}
	}
}

// MARK: - Icon

/// The app's own icon when the transfer is an update of a Library app,
/// otherwise an accent tile with a down arrow.
struct DownloadBannerIcon: View {
	let download: Download
	let size: CGFloat

	@State private var _app: AppInfoPresentable?

	var body: some View {
		Group {
			if let _app {
				FRAppIconView(app: _app, size: size)
			} else {
				RoundedRectangle(cornerRadius: size / 4, style: .continuous)
					.fill(BS.accent)
					.overlay(
						Image(systemName: "arrow.down")
							.font(.system(size: size * 0.45, weight: .semibold))
							.foregroundStyle(.white)
					)
			}
		}
		.frame(width: size, height: size)
		.task(id: download.id) {
			_app = Self.libraryApp(for: download)
		}
		.accessibilityHidden(true)
	}

	/// Manual updates are started as `BatSignManualUpdate_<library uuid>`; the
	/// Library entry behind that uuid has the icon.
	static func libraryApp(for download: Download) -> AppInfoPresentable? {
		let prefix = "\(BatSignAuto.manualUpdatePrefix)_"
		guard download.id.hasPrefix(prefix) else { return nil }
		let uuid = String(download.id.dropFirst(prefix.count))
		guard !uuid.isEmpty else { return nil }

		let context = Storage.shared.context
		let predicate = NSPredicate(format: "uuid == %@", uuid)

		let imported: NSFetchRequest<Imported> = Imported.fetchRequest()
		imported.predicate = predicate
		imported.fetchLimit = 1
		if let app = (try? context.fetch(imported))?.first { return app }

		let signed: NSFetchRequest<Signed> = Signed.fetchRequest()
		signed.predicate = predicate
		signed.fetchLimit = 1
		return (try? context.fetch(signed))?.first
	}
}

// MARK: - Progress bar

/// 5 pt bar, 3 pt radius, accent 16 % track. While moving, a white 55 %
/// highlight sweeps across the fill every 1.6 s — off with Reduce Motion.
struct DownloadBannerProgressBar: View {
	var fraction: Double
	var tint: Color
	var sweeps: Bool

	@Environment(\.accessibilityReduceMotion) private var _reduceMotion

	private static let sweepPeriod: TimeInterval = 1.6

	var body: some View {
		GeometryReader { geometry in
			let width = geometry.size.width * CGFloat(min(max(fraction, 0), 1))
			ZStack(alignment: .leading) {
				RoundedRectangle(cornerRadius: 3, style: .continuous)
					.fill(tint.opacity(0.16))
				RoundedRectangle(cornerRadius: 3, style: .continuous)
					.fill(tint)
					.frame(width: width)
					.overlay {
						if sweeps, !_reduceMotion, width > 0 {
							_sweep(width: width)
						}
					}
					.clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
			}
		}
		.frame(height: 5)
		.animation(.linear(duration: 0.2), value: fraction)
		.accessibilityHidden(true)
	}

	/// The highlight's position comes from the clock, so it keeps sweeping the
	/// whole fill even as the fill grows.
	private func _sweep(width: CGFloat) -> some View {
		TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { context in
			let t = context.date.timeIntervalSinceReferenceDate
				.truncatingRemainder(dividingBy: Self.sweepPeriod) / Self.sweepPeriod
			LinearGradient(
				colors: [.clear, .white.opacity(0.55), .clear],
				startPoint: .leading,
				endPoint: .trailing
			)
			.frame(width: width)
			// -100 % → +100 %, like the mock's translateX keyframes.
			.offset(x: width * CGFloat(t * 2 - 1))
		}
		.frame(width: width, alignment: .leading)
		.allowsHitTesting(false)
	}
}

// MARK: - Formatting

enum DownloadBannerFormat {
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
