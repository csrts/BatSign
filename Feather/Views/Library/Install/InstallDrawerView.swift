//
//  InstallDrawerView.swift
//  Feather
//
//  The install drawer (v3): a floating panel at the bottom of the screen,
//  inset 8pt with 46pt corners, as tall as its content, on a gradient in the
//  app icon's own colours (InstallDrawerBackground). The app's icon, its
//  name and stage, a big percentage, a ten-segment step bar and a live step
//  line. A download is step 1 of the same drawer. Tapping the step line (or
//  holding and dragging the panel up) shows the install log; dragging down
//  puts the drawer away without stopping the install.
//
//  Used twice: by the manual install (InstallPreviewView, through
//  `.installDrawer(item:)`) and by the automatic pipeline
//  (InstallDrawerPresenter, presented over whatever is on top of the app).
//  Both are fed by an InstallJob; neither starts work of its own.
//
//  The container is a transparent full-screen UIKit presentation rather than
//  a system sheet: a sheet is pinned to the bottom edge with its own
//  background, corners and detent heights, and the panel is none of those.
//

import SwiftUI
import UIKit
import NimbleViews

// MARK: - Style

enum InstallDrawerStyle {
	// Panel
	static let inset: CGFloat = 8
	static let cornerRadius: CGFloat = 46
	static let horizontalPadding: CGFloat = 20
	static let topPadding: CGFloat = 10
	static let bottomPadding: CGFloat = 20
	/// Wider screens (iPad) keep a phone-width panel.
	static let maxWidth: CGFloat = 560
	static let shadowOpacity = 0.22
	static let shadowY: CGFloat = 20
	static let shadowRadius: CGFloat = 50
	static let dimOpacity = 0.10
	/// The expanded panel stops this far below the top safe area.
	static let expandedTopGap: CGFloat = 24

	// Colours (light / dark), from the spec. The accent the drawer draws with
	// is the icon's (`installDrawerAccent`); `tint` is its fallback.
	static let tint = dynamic(0x0088FF, 0x0091FF)
	static let ok = dynamic(0x34C759, 0x30D158)
	static let bad = dynamic(0xFF383C, 0xFF4245)
	static let secondaryText = dynamic(0x6C6C70, 0x98989F)
	static let tertiary = dynamic(0xAEAEB2, 0x636366)
	/// Translucent, so it sits on the icon-tinted background (v3).
	static let chip = Color(dynamicUI(0x787880, 0x787880, lightAlpha: 0.16, darkAlpha: 0.32))
	static let hairline = Color(UIColor { traits in
		traits.userInterfaceStyle == .dark
			? UIColor(red: 84 / 255, green: 84 / 255, blue: 88 / 255, alpha: 0.6)
			: UIColor(red: 60 / 255, green: 60 / 255, blue: 67 / 255, alpha: 0.18)
	})

	// Grabber: the label colour at 22%.
	static let grabberSize = CGSize(width: 36, height: 5)
	static let grabberOpacity = 0.22
	static let grabberBottom: CGFloat = 12

	// Header
	static let headerSpacing: CGFloat = 14
	static let iconSize: CGFloat = 56
	static let iconRadius: CGFloat = 13
	static let iconShadowOpacity = 0.18
	static let iconShadowY: CGFloat = 4
	static let iconShadowRadius: CGFloat = 7
	static let nameFont = Font.system(size: 19, weight: .semibold, design: .rounded)
	static let stageFont = Font.system(size: 14)
	/// "2 more", after the app's name.
	static let moreFont = Font.system(size: 11, weight: .semibold)
	static let moreSpacing: CGFloat = 8
	static let morePadding = EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8)
	static let percentFont = Font.system(size: 30, weight: .bold, design: .rounded)
	static let percentSignFont = Font.system(size: 16, weight: .bold, design: .rounded)
	static let outcomeGlyphSize: CGFloat = 30
	/// Room the percentage leaves on its right for the cancel button.
	static let cancelClearance: CGFloat = 36

	// Cancel
	static let cancelSize: CGFloat = 30
	static let cancelHitSize: CGFloat = 44
	static let cancelGlyphFont = Font.system(size: 12, weight: .bold)
	static let cancelTop: CGFloat = 12
	static let cancelTrailing: CGFloat = 14

	// Step bar
	static let segmentHeight: CGFloat = 4
	static let segmentSpacing: CGFloat = 3
	static let segmentRadius: CGFloat = 2
	static let segmentPendingOpacity = 0.18
	static let segmentBreathMin = 0.35
	/// One full breath (in and out).
	static let segmentBreathPeriod: Double = 1.2
	static let stepBarTop: CGFloat = 16

	// Step line
	static let stepLineTop: CGFloat = 10
	static let stepLineFont = Font.system(size: 12, design: .monospaced)
	static let stepLineEmphasisFont = Font.system(size: 12, weight: .medium, design: .monospaced)
	static let toggleFont = Font.system(size: 12, weight: .semibold)
	static let toggleChevronFont = Font.system(size: 11, weight: .semibold)
	static let toggleRotation = Animation.easeInOut(duration: 0.3)
	/// The done state's step line, under the header.
	static let doneLineTop: CGFloat = 10

	// Buttons
	static let buttonFont = Font.system(size: 16, weight: .semibold)
	static let buttonHeight: CGFloat = 48
	static let buttonSpacing: CGFloat = 10
	static let buttonsTop: CGFloat = 16
	/// Between a failure's reason and its buttons.
	static let failedButtonsTop: CGFloat = 20

	/// Space between the top part and the log.
	static let logTop: CGFloat = 16

	// Gestures
	/// How far the panel must be pulled up before the log appears.
	static let revealDistance: CGFloat = 24
	/// How far a pinned-open panel must be pulled down to close the log.
	static let collapseDistance: CGFloat = 60
	/// How far it must be pulled down (or flung) to be put away.
	static let dismissDistance: CGFloat = 90
	static let dismissPredicted: CGFloat = 220

	static let spring = Animation.spring(response: 0.4, dampingFraction: 0.86)
	/// How long the exit animation is given before the container goes.
	static let exitDuration: TimeInterval = 0.35

	// The "copied" toast
	static let toastTop: CGFloat = 6
	static let toastFont = Font.system(size: 14, weight: .semibold)
	static let toastGlyphFont = Font.system(size: 14, weight: .semibold)
	static let toastDuration: TimeInterval = 1.5

	/// How long a finished install stays on screen before the drawer goes.
	static let autoDismissDelay: TimeInterval = 3
	/// How long "Added to Library" (a download only) stays.
	static let importedDismissDelay: TimeInterval = 1.5

	// The percentage
	/// At most this often, and only when the whole number changes.
	static let percentInterval: TimeInterval = 0.25
	static let percentAnimation = Animation.easeOut(duration: 0.2)

	static func dynamicUI(_ light: UInt32, _ dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> UIColor {
		UIColor { traits in
			let isDark = traits.userInterfaceStyle == .dark
			let value = isDark ? dark : light
			return UIColor(
				red: CGFloat((value >> 16) & 0xFF) / 255,
				green: CGFloat((value >> 8) & 0xFF) / 255,
				blue: CGFloat(value & 0xFF) / 255,
				alpha: isDark ? darkAlpha : lightAlpha
			)
		}
	}

	static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
		Color(dynamicUI(light, dark))
	}
}

// MARK: - Actions

/// What the drawer's buttons do. A nil action hides its button.
struct InstallDrawerActions {
	var cancel: (() -> Void)?
	var done: () -> Void
	var open: (() -> Void)?
	var close: () -> Void
	var retry: (() -> Void)?
	/// "Continue" for a download that can pick up where it stopped.
	var retryTitle: String? = nil
	/// The other jobs waiting their turn ("N more"), and how to cancel one.
	var queued: [InstallJob] = []
	var cancelQueued: ((InstallJob) -> Void)? = nil
}

// MARK: - Chrome state

/// The state the container and the panel share: whether the panel is on
/// screen, whether the log is out, and how the drawer is put away.
@MainActor
final class InstallDrawerChrome: ObservableObject {
	/// Drives the enter / exit animation.
	@Published var isShown = false
	@Published var isExpanded = false
	/// Opened by a tap (or VoiceOver): stays open until closed the same way
	/// or dragged down. Opened by press-and-drag: springs back on release.
	@Published var isPinned = false
	/// `-drawerdemoexpand`: open from the start.
	var holdsOpen = false
	/// The user put the drawer away (drag down, a tap on the dimmed page,
	/// escape). The install goes on.
	var onUserDismiss: () -> Void = {}
	/// Close the drawer from one of its own buttons.
	var requestDismiss: () -> Void = {}

	func setExpanded(_ expanded: Bool, pinned: Bool) {
		withAnimation(InstallDrawerStyle.spring) {
			isExpanded = expanded
			isPinned = expanded && pinned
		}
	}

	func toggleLog() {
		setExpanded(!isExpanded, pinned: true)
	}

	/// A short message at the top of the screen ("已复制完整日志").
	@Published private(set) var toast: String?
	private var _toastTask: Task<Void, Never>?

	func showToast(_ message: String) {
		withAnimation(.easeOut(duration: 0.2)) { toast = message }
		_toastTask?.cancel()
		_toastTask = Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: UInt64(InstallDrawerStyle.toastDuration * 1_000_000_000))
			guard !Task.isCancelled, let self else { return }
			withAnimation(.easeIn(duration: 0.3)) { self.toast = nil }
		}
	}
}

private struct InstallDrawerChromeKey: EnvironmentKey {
	static let defaultValue: InstallDrawerChrome? = nil
}

private struct InstallDrawerMaxHeightKey: EnvironmentKey {
	static let defaultValue: CGFloat = 640
}

extension EnvironmentValues {
	/// The drawer container a view is hosted in, if any.
	var installDrawerChrome: InstallDrawerChrome? {
		get { self[InstallDrawerChromeKey.self] }
		set { self[InstallDrawerChromeKey.self] = newValue }
	}

	/// The panel's height with the log out.
	var installDrawerMaxHeight: CGFloat {
		get { self[InstallDrawerMaxHeightKey.self] }
		set { self[InstallDrawerMaxHeightKey.self] = newValue }
	}
}

// MARK: - Panel

/// The floating panel. Height fits its content; with the log out it is as
/// tall as the screen allows.
struct InstallDrawerPanel: View {
	@ObservedObject var job: InstallJob
	var actions: InstallDrawerActions
	@ObservedObject var chrome: InstallDrawerChrome

	@Environment(\.installDrawerMaxHeight) private var _maxHeight
	@Environment(\.colorScheme) private var _colorScheme
	@Environment(\.accessibilityReduceMotion) private var _reduceMotion
	@State private var _dragOffset: CGFloat = 0
	/// Whether the log was out when the current drag began; nil between drags.
	@State private var _dragStartedExpanded: Bool?

	private var _shape: RoundedRectangle {
		RoundedRectangle(cornerRadius: InstallDrawerStyle.cornerRadius, style: .continuous)
	}

	private var _colors: InstallDrawerColors {
		InstallDrawerColors.resolve(job.iconPalette, dark: _colorScheme == .dark, tone: job.drawerTone)
	}

	var body: some View {
		let colors = _colors
		VStack(spacing: 0) {
			InstallDrawerTop(job: job, actions: actions, chrome: chrome)
				.padding(.horizontal, InstallDrawerStyle.horizontalPadding)
				.padding(.top, InstallDrawerStyle.topPadding)
				.padding(.bottom, chrome.isExpanded ? 0 : InstallDrawerStyle.bottomPadding)
				.contentShape(Rectangle())
				.gesture(_drag)

			if chrome.isExpanded {
				InstallLogView(job: job)
					.frame(maxHeight: .infinity)
					.padding(.top, InstallDrawerStyle.logTop)
					.padding(.horizontal, InstallDrawerStyle.horizontalPadding)
					.padding(.bottom, InstallDrawerStyle.bottomPadding)
					.transition(.opacity.combined(with: .offset(y: 10)))
			}
		}
		.frame(maxWidth: .infinity)
		.frame(height: chrome.isExpanded ? _maxHeight : nil, alignment: .top)
		.environment(\.installDrawerAccent, InstallDrawerAccent(color: colors.accent.color, onColor: colors.onAccent))
		// Opaque: the page behind never reads through.
		.background(
			InstallDrawerBackground(colors: colors, drifts: job.outcome == .running && !_reduceMotion)
		)
		.clipShape(_shape)
		.overlay(_shape.strokeBorder(InstallDrawerStyle.hairline, lineWidth: 0.5))
		.background(InstallDrawerShadow(shape: _shape))
		.overlay(alignment: .topTrailing) { _cancelButton() }
		.offset(y: _dragOffset)
		.accessibilityElement(children: .contain)
		.accessibilityLabel(Text(String.localized("Install progress")))
		.accessibilityAction(named: Text(String.localized(chrome.isExpanded ? "Hide detailed log" : "Show detailed log"))) {
			chrome.toggleLog()
		}
		.accessibilityAction(.escape) { chrome.onUserDismiss() }
	}

	@ViewBuilder
	private func _cancelButton() -> some View {
		if job.outcome == .running, let cancel = actions.cancel {
			Button(action: cancel) {
				Image(systemName: "xmark")
					.font(InstallDrawerStyle.cancelGlyphFont)
					.foregroundStyle(InstallDrawerStyle.secondaryText)
					.frame(width: InstallDrawerStyle.cancelSize, height: InstallDrawerStyle.cancelSize)
					.background(Circle().fill(InstallDrawerStyle.chip))
					.frame(width: InstallDrawerStyle.cancelHitSize, height: InstallDrawerStyle.cancelHitSize)
					.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.accessibilityLabel(Text(String.localized(job.isRunning(.download) ? "Cancel download" : "Cancel install")))
			.padding(.top, InstallDrawerStyle.cancelTop - (InstallDrawerStyle.cancelHitSize - InstallDrawerStyle.cancelSize) / 2)
			.padding(.trailing, InstallDrawerStyle.cancelTrailing - (InstallDrawerStyle.cancelHitSize - InstallDrawerStyle.cancelSize) / 2)
			.transition(.opacity)
		}
	}

	/// Down: follow the finger, and put the drawer away past a distance.
	/// Up: show the log while held (or, if it was opened by a tap, leave it).
	private var _drag: some Gesture {
		DragGesture(minimumDistance: 6, coordinateSpace: .global)
			.onChanged { value in
				let dy = value.translation.height
				if _dragStartedExpanded == nil { _dragStartedExpanded = chrome.isExpanded }
				// Open already: nothing follows the finger; release decides.
				guard _dragStartedExpanded == false, !chrome.isExpanded else { return }
				if dy < -InstallDrawerStyle.revealDistance {
					withAnimation(InstallDrawerStyle.spring) { _dragOffset = 0 }
					chrome.setExpanded(true, pinned: false)
				} else {
					// A little give upwards; the full distance downwards.
					_dragOffset = dy > 0 ? dy : dy * 0.25
				}
			}
			.onEnded { value in
				let dy = value.translation.height
				let startedExpanded = _dragStartedExpanded ?? false
				_dragStartedExpanded = nil

				if startedExpanded {
					if dy > InstallDrawerStyle.collapseDistance {
						chrome.setExpanded(false, pinned: false)
					}
					return
				}
				if chrome.isExpanded {
					// Opened by this drag: let go, and it springs back.
					if !chrome.isPinned { chrome.setExpanded(false, pinned: false) }
					withAnimation(InstallDrawerStyle.spring) { _dragOffset = 0 }
					return
				}
				if dy > InstallDrawerStyle.dismissDistance
					|| value.predictedEndTranslation.height > InstallDrawerStyle.dismissPredicted {
					chrome.onUserDismiss()
				} else {
					withAnimation(InstallDrawerStyle.spring) { _dragOffset = 0 }
				}
			}
	}
}

// MARK: - Shadow

/// The panel's drop shadow, drawn only outside the panel: under a
/// translucent surface a shadow would otherwise show through it.
private struct InstallDrawerShadow: View {
	let shape: RoundedRectangle

	var body: some View {
		shape
			.fill(Color.black)
			.shadow(
				color: .black.opacity(InstallDrawerStyle.shadowOpacity),
				radius: InstallDrawerStyle.shadowRadius,
				x: 0,
				y: InstallDrawerStyle.shadowY
			)
			.mask(
				Rectangle()
					.padding(-(InstallDrawerStyle.shadowRadius * 2 + InstallDrawerStyle.shadowY))
					.overlay(shape.fill(Color.black).blendMode(.destinationOut))
					.compositingGroup()
			)
			.allowsHitTesting(false)
			.accessibilityHidden(true)
	}
}

// MARK: - Top part

/// Grabber, header, then the state's own rows: the step bar and live line
/// while running, the done line and buttons when installed, the bar, the
/// reason and buttons when it failed.
private struct InstallDrawerTop: View {
	@ObservedObject var job: InstallJob
	let actions: InstallDrawerActions
	@ObservedObject var chrome: InstallDrawerChrome

	var body: some View {
		VStack(spacing: 0) {
			Capsule()
				.fill(Color.primary)
				.opacity(InstallDrawerStyle.grabberOpacity)
				.frame(width: InstallDrawerStyle.grabberSize.width, height: InstallDrawerStyle.grabberSize.height)
				.padding(.bottom, InstallDrawerStyle.grabberBottom)
				.accessibilityHidden(true)

			InstallDrawerHeader(job: job, actions: actions, leavesRoomForCancel: actions.cancel != nil)

			switch job.outcome {
			case .running:
				InstallStepBar(job: job)
					.padding(.top, InstallDrawerStyle.stepBarTop)
				InstallStepLine(job: job, chrome: chrome)
					.padding(.top, InstallDrawerStyle.stepLineTop)
			case .completed:
				InstallStepLine(job: job, chrome: chrome)
					.padding(.top, InstallDrawerStyle.doneLineTop)
				InstallDrawerButtons(job: job, actions: actions)
					.padding(.top, InstallDrawerStyle.buttonsTop)
			case .imported:
				// Steps 3–10 stay not started: the bar says what happened.
				InstallStepBar(job: job)
					.padding(.top, InstallDrawerStyle.stepBarTop)
				InstallStepLine(job: job, chrome: chrome)
					.padding(.top, InstallDrawerStyle.stepLineTop)
			case .failed:
				InstallStepBar(job: job)
					.padding(.top, InstallDrawerStyle.stepBarTop)
				InstallStepLine(job: job, chrome: chrome)
					.padding(.top, InstallDrawerStyle.stepLineTop)
				InstallDrawerButtons(job: job, actions: actions)
					.padding(.top, InstallDrawerStyle.failedButtonsTop)
			}
		}
		.animation(InstallDrawerStyle.spring, value: job.outcome)
	}
}

// MARK: - Header

private struct InstallDrawerHeader: View {
	@ObservedObject var job: InstallJob
	let actions: InstallDrawerActions
	let leavesRoomForCancel: Bool

	@Environment(\.installDrawerAccent) private var _accent

	var body: some View {
		HStack(spacing: InstallDrawerStyle.headerSpacing) {
			InstallJobIconView(job: job, size: InstallDrawerStyle.iconSize, radius: InstallDrawerStyle.iconRadius)

			VStack(alignment: .leading, spacing: 2) {
				HStack(spacing: InstallDrawerStyle.moreSpacing) {
					Text(job.appName)
						.font(InstallDrawerStyle.nameFont)
						.foregroundStyle(.primary)
						.lineLimit(1)
						.layoutPriority(1)
					if !actions.queued.isEmpty {
						InstallDrawerMoreCapsule(queued: actions.queued, cancel: actions.cancelQueued)
					}
				}
				InstallStageText(job: job)
			}
			.frame(maxWidth: .infinity, alignment: .leading)

			_trailing()
		}
	}

	@ViewBuilder
	private func _trailing() -> some View {
		switch job.outcome {
		case .running:
			InstallDrawerPercent(progress: job.progress, color: _accent.color)
				.padding(.trailing, leavesRoomForCancel ? InstallDrawerStyle.cancelClearance : 0)
		case .completed, .imported:
			Image(systemName: "checkmark.circle")
				.font(.system(size: InstallDrawerStyle.outcomeGlyphSize, weight: .regular))
				.foregroundStyle(InstallDrawerStyle.ok)
				.accessibilityHidden(true)
				.transition(.scale.combined(with: .opacity))
		case .failed:
			// The danger stage text says it (v3 reference: nothing on the right).
			EmptyView()
		}
	}
}

/// "正在下载", "等待网络…", "等待系统安装", "已安装到主屏幕", "已导入资源库"…
private struct InstallStageText: View {
	@ObservedObject var job: InstallJob

	var body: some View {
		Text(_stage)
			.font(InstallDrawerStyle.stageFont)
			.foregroundStyle(_color)
			.lineLimit(1)
	}

	private var _stage: String {
		switch job.outcome {
		case .running:
			guard let step = job.steps.first(where: { $0.state == .running }) else {
				// Unpacked, and waiting for the signing queue to reach it.
				return job.hasFinished(.unpack) ? .localized("Waiting to sign") : (job.currentStep?.kind.stageTitle ?? "")
			}
			if step.kind == .download {
				switch job.downloadPhase {
				case .waitingForNetwork: return .localized("Waiting for the network…")
				case .retrying: return .localized("Reconnecting…")
				default: break
				}
			}
			return step.kind.stageTitle
		case .completed:
			return .localized("Installed to Home Screen")
		case .imported:
			return .localized("Added to Library")
		case .failed:
			if let step = job.steps.first(where: { $0.state == .failed }) {
				return .localized("%@ failed", arguments: step.displayTitle)
			}
			return .localized("Failed")
		}
	}

	private var _color: Color {
		switch job.outcome {
		case .running: return InstallDrawerStyle.secondaryText
		case .completed, .imported: return InstallDrawerStyle.ok
		case .failed: return InstallDrawerStyle.bad
		}
	}
}

/// "还有 N 个" after the app's name. A menu of the jobs waiting their turn,
/// each of which can be cancelled.
private struct InstallDrawerMoreCapsule: View {
	let queued: [InstallJob]
	let cancel: ((InstallJob) -> Void)?

	var body: some View {
		Menu {
			ForEach(queued) { job in
				if let cancel {
					Button(role: .destructive) {
						cancel(job)
					} label: {
						Label(String.localized("Cancel %@", arguments: job.appName), systemImage: "xmark.circle")
					}
				} else {
					Text(job.appName)
				}
			}
		} label: {
			Text(String.localized("%lld more", arguments: queued.count))
				.font(InstallDrawerStyle.moreFont)
				.foregroundStyle(InstallDrawerStyle.secondaryText)
				.monospacedDigit()
				.lineLimit(1)
				.fixedSize()
				.padding(InstallDrawerStyle.morePadding)
				.background(Capsule().fill(InstallDrawerStyle.chip))
				.contentShape(Capsule())
		}
		.menuStyle(.button)
		.buttonStyle(.plain)
		.accessibilityLabel(Text(String.localized("%lld more", arguments: queued.count)))
	}
}

/// The big percentage. Redrawn at most every 0.25 s and only when the whole
/// number changes, so the digits roll instead of flickering.
private struct InstallDrawerPercent: View {
	let progress: Double
	let color: Color

	@State private var _shown: Int?
	@State private var _stamp: Date = .distantPast
	@State private var _pending: Task<Void, Never>?

	private var _target: Int {
		// 100 only for an install that landed; the running job caps at 99.
		min(99, Int((progress * 100).rounded(.down)))
	}

	var body: some View {
		let value = _shown ?? _target
		(
			Text(verbatim: "\(value)").font(InstallDrawerStyle.percentFont)
			+ Text(verbatim: "%").font(InstallDrawerStyle.percentSignFont)
		)
		.monospacedDigit()
		.foregroundStyle(color)
		.contentTransition(.numericText())
		.lineLimit(1)
		.fixedSize()
		.accessibilityLabel(Text(verbatim: "\(value)%"))
		.onAppear {
			_shown = _target
			_stamp = Date()
		}
		.onChange(of: _target) { _ in _refresh() }
		.onDisappear {
			_pending?.cancel()
			_pending = nil
		}
	}

	private func _refresh() {
		guard _target != _shown else { return }
		let elapsed = Date().timeIntervalSince(_stamp)
		if elapsed >= InstallDrawerStyle.percentInterval {
			_apply()
			return
		}
		guard _pending == nil else { return }
		_pending = Task { @MainActor in
			try? await Task.sleep(nanoseconds: UInt64((InstallDrawerStyle.percentInterval - elapsed) * 1_000_000_000))
			_pending = nil
			guard !Task.isCancelled else { return }
			_apply()
		}
	}

	private func _apply() {
		_stamp = Date()
		guard _target != _shown else { return }
		withAnimation(InstallDrawerStyle.percentAnimation) { _shown = _target }
	}
}

// MARK: - Icon

/// The app's icon from its uuid directory — values only, so a Library row
/// deleted while the drawer is up does not take the icon with it. Without
/// one: an accent tile with `app.dashed` (`arrow.down` for a download that
/// has no app yet). Reports the icon to the job, which reads its palette for
/// the drawer's background.
struct InstallJobIconView: View {
	@ObservedObject var job: InstallJob
	let size: CGFloat
	var radius: CGFloat = InstallDrawerStyle.iconRadius

	@Environment(\.colorScheme) private var _colorScheme
	@StateObject private var _loader = FRAppIconLoader()
	@AppStorage("Feather.userTintColor") private var _tint: String = "#848ef9"
	@AppStorage("Feather.shouldTintIcons") private var _shouldTint: Bool = false
	@AppStorage("Feather.shouldChangeIconsBasedOffStyle") private var _dynamic: Bool = false

	var body: some View {
		let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
		Group {
			if let image = job.presetIcon ?? _loader.image {
				Image(uiImage: image)
					.resizable()
					.scaledToFill()
			} else {
				ZStack {
					InstallDrawerStyle.tint
					Image(systemName: job.downloadID != nil && job.iconDirectory == nil ? "arrow.down" : "app.dashed")
						.font(.system(size: size * 0.46, weight: .medium))
						.foregroundStyle(.white)
				}
			}
		}
		.frame(width: size, height: size)
		.clipShape(shape)
		.overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
		.shadow(
			color: Color.black.opacity(InstallDrawerStyle.iconShadowOpacity),
			radius: InstallDrawerStyle.iconShadowRadius,
			x: 0,
			y: InstallDrawerStyle.iconShadowY
		)
		.accessibilityHidden(true)
		.task(id: "\(job.iconDirectory?.path ?? "")\(_colorScheme == .dark)\(_tint)\(_shouldTint)\(_dynamic)") {
			if let preset = job.presetIcon {
				job.noteIcon(preset)
				return
			}
			guard let directory = job.iconDirectory else { return }
			_loader.load(
				baseURL: directory,
				findsAppInside: true,
				appearance: _colorScheme == .dark ? .dark : .light,
				tint: _tint,
				isTinted: _shouldTint,
				dynamic: _dynamic
			)
		}
		.onReceive(_loader.$image) { image in
			if let image { job.noteIcon(image) }
		}
	}
}

// MARK: - Step bar

/// One segment per step: done in the accent, the current one filling with
/// its own progress (or breathing when it has none, or while the download
/// waits for the network), the rest faint; the failed one red.
private struct InstallStepBar: View {
	@ObservedObject var job: InstallJob
	@Environment(\.installDrawerAccent) private var _accent

	var body: some View {
		let currentID = job.outcome == .running ? job.steps.first(where: { $0.state == .running })?.id : nil
		let waiting = job.downloadPhase == .waitingForNetwork || job.downloadPhase == .retrying
		HStack(spacing: InstallDrawerStyle.segmentSpacing) {
			ForEach(job.steps) { step in
				let isCurrent = step.id == currentID
				InstallStepSegment(
					color: _color(for: step, isCurrent: isCurrent),
					track: _accent.color.opacity(InstallDrawerStyle.segmentPendingOpacity),
					fill: isCurrent ? job.runningFraction : nil,
					breathes: isCurrent && (job.runningFraction == nil || waiting)
				)
			}
		}
		.accessibilityHidden(true)
	}

	private func _color(for step: InstallStep, isCurrent: Bool) -> Color {
		if isCurrent { return _accent.color }
		switch step.state {
		case .done, .skipped, .running: return _accent.color
		case .failed: return InstallDrawerStyle.bad
		case .pending: return _accent.color.opacity(InstallDrawerStyle.segmentPendingOpacity)
		}
	}
}

private struct InstallStepSegment: View {
	let color: Color
	let track: Color
	/// The current step's own fraction: the segment fills left to right.
	let fill: Double?
	let breathes: Bool

	@Environment(\.accessibilityReduceMotion) private var _reduceMotion
	@State private var _dim = false

	var body: some View {
		let animates = breathes && !_reduceMotion
		let shape = RoundedRectangle(cornerRadius: InstallDrawerStyle.segmentRadius, style: .continuous)
		Group {
			if let fill {
				GeometryReader { geometry in
					ZStack(alignment: .leading) {
						shape.fill(track)
						Rectangle()
							.fill(color)
							.frame(width: geometry.size.width * CGFloat(min(max(fill, 0), 1)))
							.animation(.linear(duration: 0.25), value: fill)
					}
					.clipShape(shape)
				}
			} else {
				shape.fill(color)
			}
		}
		.frame(height: InstallDrawerStyle.segmentHeight)
		.opacity(animates && _dim ? InstallDrawerStyle.segmentBreathMin : 1)
		.animation(
			animates
				? .easeInOut(duration: InstallDrawerStyle.segmentBreathPeriod / 2).repeatForever(autoreverses: true)
				: .easeOut(duration: 0.2),
			value: _dim
		)
		.onAppear { _dim = animates }
		.onChange(of: animates) { _dim = $0 }
	}
}

// MARK: - Step line

/// "第 1/10 步 · 6.1 MB/s · 约 9 秒" while downloading, "第 6/10 步 · 签名 ·
/// 11.0s" while signing, "第 10/10 步 · 请在系统弹窗中点“安装”" while waiting
/// for iOS, "用时 41 秒 · 10/10 步" when installed, the reason in red when it
/// failed — with "查看日志 ⌃" on the right. The whole line toggles the log.
private struct InstallStepLine: View {
	@ObservedObject var job: InstallJob
	@ObservedObject var chrome: InstallDrawerChrome
	@Environment(\.installDrawerAccent) private var _accent

	var body: some View {
		Button(action: chrome.toggleLog) {
			HStack(alignment: .firstTextBaseline, spacing: 8) {
				_text()
					.frame(maxWidth: .infinity, alignment: .leading)
				_toggle()
			}
			.frame(minHeight: 22)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.accessibilityElement(children: .combine)
		.accessibilityHint(Text(String.localized(chrome.isExpanded ? "Hide log" : "View log")))
	}

	@ViewBuilder
	private func _text() -> some View {
		switch job.outcome {
		case .running:
			TimelineView(.periodic(from: .now, by: 0.1)) { _ in
				_runningText()
					.lineLimit(1)
					.truncationMode(.tail)
			}
		case .completed, .imported:
			let done = job.steps.filter { $0.state == .done }.count
			Text(String.localized(
				"Took %ld s · %ld/%ld steps",
				arguments: max(1, Int(job.elapsed().rounded())), job.isCompleted ? job.steps.count : done, job.steps.count
			))
			.font(InstallDrawerStyle.stepLineFont)
			.foregroundStyle(InstallDrawerStyle.secondaryText)
			.monospacedDigit()
			.lineLimit(1)
			.truncationMode(.tail)
		case let .failed(reason):
			Text(reason)
				.font(InstallDrawerStyle.stepLineFont)
				.foregroundStyle(InstallDrawerStyle.bad)
				.lineLimit(2)
				.fixedSize(horizontal: false, vertical: true)
		}
	}

	private func _runningText() -> Text {
		let position = job.currentPosition
		var tail = ""
		if let step = job.currentStep {
			switch step.kind {
			case .download where step.state == .running:
				tail = " · " + (job.downloadLine ?? String.localized("Connecting…"))
			case .install where step.state == .running && job.runningFraction == nil:
				// Nothing from the system yet: it is waiting on the user.
				tail = " · " + String.localized("Tap “Install” in the system prompt")
			default:
				tail = " · " + step.displayTitle
				if step.state == .running, let duration = step.duration {
					tail += " · " + InstallLogFormat.duration(duration)
				}
			}
		}
		return Text(String.localized("Step %ld/%ld", arguments: position.index, position.count))
			.font(InstallDrawerStyle.stepLineEmphasisFont)
			.foregroundColor(.primary)
			+ Text(verbatim: tail)
			.font(InstallDrawerStyle.stepLineFont)
			.foregroundColor(InstallDrawerStyle.secondaryText)
	}

	@ViewBuilder
	private func _toggle() -> some View {
		HStack(spacing: 3) {
			Text(String.localized(chrome.isExpanded ? "Hide log" : "View log"))
				.font(InstallDrawerStyle.toggleFont)
			Image(systemName: "chevron.up")
				.font(InstallDrawerStyle.toggleChevronFont)
				.rotationEffect(.degrees(chrome.isExpanded ? 180 : 0))
				.animation(InstallDrawerStyle.toggleRotation, value: chrome.isExpanded)
		}
		.foregroundStyle(_accent.color)
		.fixedSize()
	}
}

// MARK: - Buttons

private struct InstallDrawerButtons: View {
	@ObservedObject var job: InstallJob
	let actions: InstallDrawerActions
	@Environment(\.installDrawerAccent) private var _accent

	var body: some View {
		HStack(spacing: InstallDrawerStyle.buttonSpacing) {
			switch job.outcome {
			case .running, .imported:
				EmptyView()
			case .completed:
				_button(.localized("Done"), primary: false, action: actions.done)
				if let open = actions.open {
					_button(.localized("Open"), primary: true, action: open)
				}
			case .failed:
				_button(.localized("Close"), primary: false, action: actions.close)
				if let retry = actions.retry {
					_button(actions.retryTitle ?? .localized("Retry"), primary: true, action: retry)
				}
			}
		}
	}

	private func _button(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Text(title)
				.font(InstallDrawerStyle.buttonFont)
				.foregroundStyle(primary ? _accent.onColor : Color.primary)
				.frame(maxWidth: .infinity, minHeight: InstallDrawerStyle.buttonHeight)
				.background(Capsule().fill(primary ? _accent.color : InstallDrawerStyle.chip))
				.contentShape(Capsule())
		}
		.buttonStyle(.plain)
	}
}

// MARK: - Container

/// Full screen, transparent: a 10% dim that puts the drawer away when
/// tapped, and the panel at the bottom, sliding in and out.
private struct InstallDrawerContainer<Panel: View>: View {
	@ObservedObject var chrome: InstallDrawerChrome
	let panel: Panel

	@State private var _panelHeight: CGFloat = 0

	var body: some View {
		GeometryReader { geometry in
			let top = geometry.safeAreaInsets.top
			let fullHeight = geometry.size.height + top + geometry.safeAreaInsets.bottom
			let maxPanel = max(240, fullHeight - top - InstallDrawerStyle.expandedTopGap - InstallDrawerStyle.inset)
			ZStack(alignment: .bottom) {
				Color.black
					.opacity(chrome.isShown ? InstallDrawerStyle.dimOpacity : 0)
					.contentShape(Rectangle())
					.onTapGesture { chrome.onUserDismiss() }
					.accessibilityHidden(true)

				panel
					.environment(\.installDrawerMaxHeight, maxPanel)
					.frame(maxWidth: InstallDrawerStyle.maxWidth)
					.background(
						GeometryReader { proxy in
							Color.clear.preference(key: InstallDrawerHeightKey.self, value: proxy.size.height)
						}
					)
					.padding(.horizontal, InstallDrawerStyle.inset)
					.padding(.bottom, InstallDrawerStyle.inset)
					.offset(y: chrome.isShown ? 0 : (_panelHeight > 0 ? _panelHeight : 420) + 60)
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
			.ignoresSafeArea()
		}
		.overlay(alignment: .top) {
			if let toast = chrome.toast {
				InstallDrawerToast(message: toast)
					.padding(.top, InstallDrawerStyle.toastTop)
					.transition(.opacity.combined(with: .offset(y: -8)))
			}
		}
		.onPreferenceChange(InstallDrawerHeightKey.self) { _panelHeight = $0 }
		.onAppear {
			DispatchQueue.main.async {
				withAnimation(InstallDrawerStyle.spring) { chrome.isShown = true }
			}
		}
	}
}

/// "✓ 已复制完整日志" on a glass capsule, under the top safe area.
private struct InstallDrawerToast: View {
	let message: String

	var body: some View {
		HStack(spacing: 6) {
			Image(systemName: "checkmark")
				.font(InstallDrawerStyle.toastGlyphFont)
				.foregroundStyle(InstallDrawerStyle.ok)
			Text(message)
				.font(InstallDrawerStyle.toastFont)
				.foregroundStyle(.primary)
				.lineLimit(1)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 10)
		.bsGlassCapsule()
		.allowsHitTesting(false)
		.accessibilityHidden(true)
	}
}

private struct InstallDrawerHeightKey: PreferenceKey {
	static var defaultValue: CGFloat = 0
	static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
		value = max(value, nextValue())
	}
}

/// The UIKit side of the container: presented over full screen with a clear
/// background, without UIKit's own animation — the panel animates itself.
@MainActor
final class InstallDrawerHostController: UIHostingController<AnyView> {
	let chrome: InstallDrawerChrome
	/// Called once the host has left the screen without being closed here
	/// (something under it was dismissed and took it along).
	var onGone: (() -> Void)?
	private var _isClosing = false

	init<Panel: View>(chrome: InstallDrawerChrome, @ViewBuilder panel: () -> Panel) {
		self.chrome = chrome
		let root = InstallDrawerContainer(chrome: chrome, panel: panel())
			.environment(\.installDrawerChrome, chrome)
		super.init(rootView: AnyView(root))
		modalPresentationStyle = .overFullScreen
		view.backgroundColor = .clear
	}

	@available(*, unavailable)
	required init?(coder aDecoder: NSCoder) {
		fatalError("init(coder:) is not supported")
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		if !_isClosing, isBeingDismissed || presentingViewController == nil {
			onGone?()
		}
	}

	/// Slide the panel out, then take the container away.
	func close(animated: Bool, completion: (() -> Void)? = nil) {
		guard !_isClosing else {
			completion?()
			return
		}
		_isClosing = true
		view.isUserInteractionEnabled = false
		let finish: () -> Void = { [weak self] in
			guard let self, let presenting = self.presentingViewController else {
				completion?()
				return
			}
			presenting.dismiss(animated: false, completion: completion)
		}
		if animated, chrome.isShown {
			withAnimation(InstallDrawerStyle.spring) { chrome.isShown = false }
			DispatchQueue.main.asyncAfter(deadline: .now() + InstallDrawerStyle.exitDuration, execute: finish)
		} else {
			finish()
		}
	}
}

// MARK: - Presenting from SwiftUI (the manual install)

extension View {
	/// Present the floating install drawer for an item, as `.sheet(item:)`
	/// would — but in the drawer's own transparent full-screen container.
	func installDrawer<Item: Identifiable, Panel: View>(
		item: Binding<Item?>,
		onDismiss: (() -> Void)? = nil,
		@ViewBuilder content: @escaping (Item) -> Panel
	) -> some View {
		background(
			InstallDrawerAnchor(item: item, onDismiss: onDismiss, content: content)
				.frame(width: 0, height: 0)
				.accessibilityHidden(true)
		)
	}

	/// The same, for a flag.
	func installDrawer<Panel: View>(
		isPresented: Binding<Bool>,
		onDismiss: (() -> Void)? = nil,
		@ViewBuilder content: @escaping () -> Panel
	) -> some View {
		installDrawer(
			item: Binding<InstallDrawerToken?>(
				get: { isPresented.wrappedValue ? InstallDrawerToken() : nil },
				set: { if $0 == nil { isPresented.wrappedValue = false } }
			),
			onDismiss: onDismiss,
			content: { _ in content() }
		)
	}
}

private struct InstallDrawerToken: Identifiable {
	var id: Int { 0 }
}

/// A zero-size view controller in the caller's hierarchy, presenting the
/// drawer from the top of its window when the item is set and taking it
/// down when the item is cleared.
private struct InstallDrawerAnchor<Item: Identifiable, Panel: View>: UIViewControllerRepresentable {
	@Binding var item: Item?
	let onDismiss: (() -> Void)?
	let content: (Item) -> Panel

	func makeCoordinator() -> Coordinator { Coordinator() }

	func makeUIViewController(context: Context) -> UIViewController {
		let controller = UIViewController()
		controller.view.backgroundColor = .clear
		controller.view.isUserInteractionEnabled = false
		return controller
	}

	func updateUIViewController(_ controller: UIViewController, context: Context) {
		let coordinator = context.coordinator
		coordinator.anchor = controller
		coordinator.onDismiss = onDismiss
		let binding = $item
		coordinator.clearItem = { binding.wrappedValue = nil }

		if let item {
			let id = AnyHashable(item.id)
			if coordinator.presentedID != id {
				coordinator.present(id: id, panel: content(item))
			}
		} else if coordinator.host != nil {
			coordinator.close(animated: true, notify: true)
		}
	}

	static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
		coordinator.close(animated: false, notify: false)
	}

	@MainActor
	final class Coordinator {
		weak var anchor: UIViewController?
		var host: InstallDrawerHostController?
		/// The item on screen (or on its way out).
		var presentedID: AnyHashable?
		var onDismiss: (() -> Void)?
		var clearItem: () -> Void = {}
		private var _attempts = 0

		func present(id: AnyHashable, panel: Panel) {
			if host != nil { close(animated: false, notify: false) }
			presentedID = id
			let chrome = InstallDrawerChrome()
			let host = InstallDrawerHostController(chrome: chrome) { panel }
			chrome.requestDismiss = { [weak self, weak host] in
				guard let self, let host, self.host === host else { return }
				self.close(animated: true, notify: true)
			}
			chrome.onUserDismiss = chrome.requestDismiss
			host.onGone = { [weak self, weak host] in
				guard let self, let host, self.host === host else { return }
				self.host = nil
				self._finish(id: id, notify: true)
			}
			self.host = host
			_attempts = 0
			_tryPresent(host, id: id)
		}

		private func _tryPresent(_ host: InstallDrawerHostController, id: AnyHashable) {
			guard self.host === host else { return }
			guard let root = anchor?.view.window?.rootViewController else {
				_retry(host, id: id)
				return
			}
			var top = root
			while let next = top.presentedViewController { top = next }
			guard !top.isBeingPresented, !top.isBeingDismissed else {
				_retry(host, id: id)
				return
			}
			top.present(host, animated: false) { [weak self, weak host] in
				guard let self, let host, self.host === host else { return }
				if host.presentingViewController == nil { self._retry(host, id: id) }
			}
		}

		/// Something else is mid-presentation (the signing sheet closing, for
		/// one): try again shortly, and give up after a few seconds.
		private func _retry(_ host: InstallDrawerHostController, id: AnyHashable) {
			_attempts += 1
			guard _attempts <= 30 else {
				self.host = nil
				_finish(id: id, notify: true)
				return
			}
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak host] in
				guard let self, let host else { return }
				self._tryPresent(host, id: id)
			}
		}

		func close(animated: Bool, notify: Bool) {
			guard let host else { return }
			self.host = nil
			let id = presentedID
			host.close(animated: animated) { [weak self] in
				self?._finish(id: id, notify: notify)
			}
		}

		private func _finish(id: AnyHashable?, notify: Bool) {
			if notify {
				clearItem()
				onDismiss?()
			}
			if presentedID == id { presentedID = nil }
		}
	}
}

// MARK: - The automatic pipeline's drawer

/// What the presenter hosts: whatever job the center says the drawer shows.
struct AutoInstallDrawerRoot: View {
	@ObservedObject private var _center = InstallJobCenter.shared
	@ObservedObject var chrome: InstallDrawerChrome

	var body: some View {
		if let job = _center.drawerJob {
			InstallDrawerPanel(job: job, actions: _actions(for: job), chrome: chrome)
				.id(job.id)
		}
	}

	private func _actions(for job: InstallJob) -> InstallDrawerActions {
		InstallDrawerActions(
			// Not while unpacking: the import cannot be stopped halfway, and
			// the queue picks the app up right after.
			cancel: job.isRunning(.unpack) ? nil : {
				InstallJobCenter.shared.cancel(job)
				InstallDrawerPresenter.shared.dismiss(byUser: true)
			},
			done: { InstallDrawerPresenter.shared.dismiss(byUser: true) },
			open: _openAction(for: job),
			close: { InstallDrawerPresenter.shared.dismiss(byUser: true) },
			retry: _retryAction(for: job),
			retryTitle: job.downloadCanResume ? .localized("Continue") : nil,
			queued: _center.queuedJobs,
			cancelQueued: { InstallJobCenter.shared.cancel($0) }
		)
	}

	/// A download that stopped and can pick up again: Continue. One that
	/// failed before it reached the Library: nothing to retry from here (Get
	/// starts it again). Anything after: the pipeline's own retry.
	private func _retryAction(for job: InstallJob) -> (() -> Void)? {
		if job.downloadCanResume, let download = job.download {
			return { DownloadManager.shared.resume(download) }
		}
		let failedKind = job.steps.first(where: { $0.state == .failed })?.kind
		if job.downloadID != nil, failedKind == .download || failedKind == .unpack {
			return nil
		}
		return { AutoSignManager.shared.retryDrawerJob(job) }
	}

	private func _openAction(for job: InstallJob) -> (() -> Void)? {
		guard let identifier = job.bundleID, !identifier.isEmpty else { return nil }
		return {
			UIApplication.openApp(with: identifier)
			InstallDrawerPresenter.shared.dismiss(byUser: true)
		}
	}
}

// MARK: - Presenter

/// Puts the automatic pipeline's drawer on screen, over whatever the user is
/// looking at, on any tab.
///
/// UIKit rather than a root SwiftUI presentation: one attached to the root
/// is silently dropped while a sheet is up, and the pipeline does not know
/// what the user has open. Presented from the top view controller it lands
/// on top of a sheet as well; it waits while an alert is up, while the app
/// is not active, and while the biometric lock is.
@MainActor
final class InstallDrawerPresenter: NSObject {
	static let shared = InstallDrawerPresenter()

	private var _host: InstallDrawerHostController?
	/// Runs (or single jobs) the user put away: not brought back on their own.
	private var _dismissedGroups: Set<String> = []
	private var _retryTask: Task<Void, Never>?
	private var _autoDismissTask: Task<Void, Never>?
	private var _autoDismissOnReturn = false

	/// True while the biometric lock is up: nothing is shown over it.
	var isSuppressed = false {
		didSet {
			guard isSuppressed != oldValue else { return }
			if isSuppressed {
				_dismissHost(animated: false)
			} else {
				presentIfPossible()
			}
		}
	}

	#if DEBUG
	/// `-drawerdemoexpand`: keep the drawer open with the log out, so the
	/// log can be looked at without holding it.
	var debugHoldOpen = false
	#endif

	private var _holdsOpen: Bool {
		#if DEBUG
		return debugHoldOpen
		#else
		return false
		#endif
	}

	/// Whether the drawer is up (or on its way up).
	var isShowing: Bool { _validatedHost() != nil }

	/// The user put this job (or its run) away: it does not come back on its
	/// own, and does not keep a newer job out of the drawer.
	func isPutAway(_ job: InstallJob) -> Bool {
		_dismissedGroups.contains(job.groupID)
	}

	/// The host, if it is still presented. Something underneath it can be
	/// dismissed (the sheet it was presented over) and take the drawer with
	/// it; such a host is forgotten here.
	private func _validatedHost() -> InstallDrawerHostController? {
		guard let host = _host else { return nil }
		if host.presentingViewController == nil, !host.isBeingPresented {
			_host = nil
			return nil
		}
		return host
	}

	/// Show the center's drawer job if it can be shown now; otherwise as soon
	/// as it can.
	func request(force: Bool) {
		guard let job = InstallJobCenter.shared.drawerJob else { return }
		if force { _dismissedGroups.remove(job.groupID) }
		presentIfPossible()
	}

	func presentIfPossible() {
		_retryTask?.cancel()
		_retryTask = nil

		guard let job = InstallJobCenter.shared.drawerJob,
			  !job.isFinished,
			  !_dismissedGroups.contains(job.groupID) else { return }
		// Already up: the hosted view follows the center's job by itself.
		guard _validatedHost() == nil else { return }
		// Not now: the foreground hand-off and the unlock ask again.
		guard UIApplication.shared.applicationState == .active, !isSuppressed else { return }

		guard let top = UIApplication.topViewController(),
			  top.view.window != nil,
			  !(top is UIAlertController),
			  !top.isBeingPresented,
			  !top.isBeingDismissed else {
			_scheduleRetry()
			return
		}

		let chrome = InstallDrawerChrome()
		if _holdsOpen {
			chrome.holdsOpen = true
			chrome.isExpanded = true
			chrome.isPinned = true
		}
		chrome.onUserDismiss = { [weak self] in self?._userPutAway() }
		chrome.requestDismiss = { [weak self] in self?.dismiss(byUser: true) }
		let host = InstallDrawerHostController(chrome: chrome) {
			AutoInstallDrawerRoot(chrome: chrome)
		}
		host.onGone = { [weak self, weak host] in
			guard let self, let host, self._host === host else { return }
			self._host = nil
		}
		_host = host
		top.present(host, animated: false) { [weak self, weak host] in
			guard let self, let host else { return }
			// Refused — something else was mid-presentation. Try again shortly.
			if host.presentingViewController == nil, self._host === host {
				self._host = nil
				self._scheduleRetry()
			}
		}
	}

	/// Close the drawer from one of its buttons, or because its job is over.
	/// The next job waiting its turn comes up once this one is away.
	func dismiss(byUser: Bool) {
		if byUser, let job = InstallJobCenter.shared.drawerJob {
			_dismissedGroups.insert(job.groupID)
		}
		_dismissHost(animated: true)
		_showNextAfterExit()
	}

	/// After the exit animation (a host presented over one still on its way
	/// out would be dismissed with it), bring up the next queued job.
	private func _showNextAfterExit() {
		DispatchQueue.main.asyncAfter(deadline: .now() + InstallDrawerStyle.exitDuration + 0.15) { [weak self] in
			guard let self, self._validatedHost() == nil else { return }
			if InstallJobCenter.shared.advance() {
				self.presentIfPossible()
			}
		}
	}

	/// The app is going to the background. With the biometric lock on, the
	/// drawer is taken down now so the lock screen can be presented; it comes
	/// back on return if its job is still running.
	func dismissForBackground() {
		guard UserDefaults.standard.bool(forKey: "BatSign.biometricLock") else { return }
		_dismissHost(animated: false)
	}

	func jobDidFinish(_ job: InstallJob) {
		_retryTask?.cancel()
		_retryTask = nil
		// Ended while the drawer was put away: the next job waiting its turn
		// may come up now.
		if _validatedHost() == nil {
			if InstallJobCenter.shared.advance() { presentIfPossible() }
			return
		}
		guard job.endedWell, !_holdsOpen else { return }
		// Finished while the user is elsewhere: the "Installed" drawer is what
		// they come back to, and its few seconds start then.
		guard UIApplication.shared.applicationState == .active else {
			_autoDismissOnReturn = true
			return
		}
		_scheduleAutoDismiss(for: job)
	}

	/// The app is frontmost again.
	func appDidBecomeActive() {
		if _autoDismissOnReturn {
			_autoDismissOnReturn = false
			if let job = InstallJobCenter.shared.drawerJob, job.endedWell, _validatedHost() != nil {
				_scheduleAutoDismiss(for: job)
				return
			}
		}
		presentIfPossible()
	}

	private func _scheduleAutoDismiss(for job: InstallJob) {
		_autoDismissTask?.cancel()
		_autoDismissTask = Task { @MainActor [weak self] in
			let delay = job.isImported ? InstallDrawerStyle.importedDismissDelay : InstallDrawerStyle.autoDismissDelay
			try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
			guard !Task.isCancelled, let self,
				  InstallJobCenter.shared.drawerJob === job,
				  let host = self._host,
				  // Someone reading the log keeps it.
				  !host.chrome.isExpanded else { return }
			self._dismissHost(animated: true)
			self._showNextAfterExit()
		}
	}

	/// Dragged down, or the page around it tapped. The install goes on; the
	/// drawer stays away for this job (or run).
	private func _userPutAway() {
		if let job = InstallJobCenter.shared.drawerJob {
			_dismissedGroups.insert(job.groupID)
		}
		_dismissHost(animated: true)
	}

	private func _dismissHost(animated: Bool) {
		_autoDismissTask?.cancel()
		_autoDismissTask = nil
		guard let host = _host else { return }
		// Never take something presented over the drawer (an outcome alert)
		// down with it: its own handler is what clears it.
		guard host.presentedViewController == nil else { return }
		_host = nil
		host.close(animated: animated)
	}

	private func _scheduleRetry() {
		_retryTask?.cancel()
		_retryTask = Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: 1_000_000_000)
			guard !Task.isCancelled else { return }
			self?.presentIfPossible()
		}
	}
}
