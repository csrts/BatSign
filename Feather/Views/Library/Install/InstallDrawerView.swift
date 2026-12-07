//
//  InstallDrawerView.swift
//  Feather
//
//  The install drawer: a bottom sheet with the app's icon inside an overall
//  progress ring, its name, the step it is on, and the buttons for the state
//  it is in. Holding and dragging it up grows it to show the terminal log
//  (InstallLogView); letting go springs it back.
//
//  Used twice: by the manual install (InstallPreviewView, presented as a
//  SwiftUI sheet from the Library) and by the automatic pipeline
//  (InstallDrawerPresenter, presented from whatever is on top of the app).
//  Both are fed by an InstallJob; neither starts work of its own.
//

import SwiftUI
import UIKit
import NimbleViews

// MARK: - Style

enum InstallDrawerStyle {
	/// The drawer's height at rest, including the home-indicator area.
	static let collapsedHeight: CGFloat = 262
	/// The height while it is held open.
	static let expandedHeight: CGFloat = 640
	static let cornerRadius: CGFloat = 34
	static let horizontalPadding: CGFloat = 18
	static let topPadding: CGFloat = 8
	static let bottomPadding: CGFloat = 12

	// Colours (light / dark), from the spec.
	static let tint = dynamic(0x0088FF, 0x0091FF)
	static let ok = dynamic(0x34C759, 0x30D158)
	static let bad = dynamic(0xFF383C, 0xFF4245)
	static let secondaryText = dynamic(0x6C6C70, 0x98989F)
	static let tertiary = dynamic(0xAEAEB2, 0x636366)
	static let chip = dynamic(0xE5E5EA, 0x2C2C2E)
	static let uiBackground = dynamicUI(0xFFFFFF, 0x1C1C1E)
	static let background = Color(uiBackground)

	// Grabber
	static let grabberSize = CGSize(width: 40, height: 5)
	static let grabberOpacity = 0.7

	// Ring and icon
	static let ringSize: CGFloat = 64
	static let ringWidth: CGFloat = 4
	static let ringTrackOpacity = 0.18
	static let iconSize: CGFloat = 48

	// Type
	static let hintFont = Font.system(size: 11)
	static let nameFont = Font.system(size: 20, weight: .bold, design: .rounded)
	static let statusFont = Font.system(size: 14)
	static let statusEmphasisFont = Font.system(size: 14, weight: .semibold)
	static let metaFont = Font.system(size: 13)
	static let buttonFont = Font.system(size: 17, weight: .semibold)

	// Buttons
	static let buttonHeight: CGFloat = 50
	static let buttonRadius: CGFloat = 16
	static let buttonSpacing: CGFloat = 10
	static let buttonsTopPadding: CGFloat = 16

	/// Space between the buttons and the log.
	static let logTopPadding: CGFloat = 14
	/// How far past its resting height the drawer must be pulled before the
	/// log appears.
	static let revealSlack: CGFloat = 40

	/// How long a finished install stays on screen before the drawer goes.
	static let autoDismissDelay: TimeInterval = 3

	static func dynamicUI(_ light: UInt32, _ dark: UInt32) -> UIColor {
		UIColor { traits in
			let value = traits.userInterfaceStyle == .dark ? dark : light
			return UIColor(
				red: CGFloat((value >> 16) & 0xFF) / 255,
				green: CGFloat((value >> 8) & 0xFF) / 255,
				blue: CGFloat(value & 0xFF) / 255,
				alpha: 1
			)
		}
	}

	static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
		Color(dynamicUI(light, dark))
	}

	/// The bottom safe-area inset of the app's window.
	@MainActor
	static var bottomInset: CGFloat {
		let window = UIApplication.shared.connectedScenes
			.compactMap { ($0 as? UIWindowScene)?.keyWindow }
			.first
		return window?.safeAreaInsets.bottom ?? 0
	}

	/// A sheet detent's value for a total drawer height. Detent heights do
	/// not include the home-indicator area, so it is taken off here to keep
	/// the drawer at the spec's total height.
	@MainActor
	static func detentValue(for total: CGFloat) -> CGFloat {
		max(160, total - bottomInset)
	}

	/// The content height at rest; anything taller is the drawer being held open.
	@MainActor
	static var restingContentHeight: CGFloat {
		detentValue(for: collapsedHeight)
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
}

// MARK: - Content

/// The drawer's content. Grows to show the log when there is room for it,
/// which is exactly while the sheet is being held open.
struct InstallDrawerContent: View {
	@ObservedObject var job: InstallJob
	var actions: InstallDrawerActions
	/// Show the log regardless of height (a full-height sheet has the room).
	var alwaysShowsLog = false

	var body: some View {
		let resting = InstallDrawerStyle.restingContentHeight
		return GeometryReader { geometry in
			let showsLog = alwaysShowsLog
				|| geometry.size.height > resting + InstallDrawerStyle.revealSlack
			VStack(spacing: 0) {
				_grabber()
				Text(String.localized("Hold and drag up for the detailed log"))
					.font(InstallDrawerStyle.hintFont)
					.foregroundStyle(InstallDrawerStyle.secondaryText)
					.frame(maxWidth: .infinity)
					.padding(.bottom, 8)
					.opacity(alwaysShowsLog ? 0 : 1)

				InstallDrawerHeader(job: job)

				InstallDrawerButtons(job: job, actions: actions)
					.padding(.top, InstallDrawerStyle.buttonsTopPadding)

				if showsLog {
					InstallLogView(job: job)
						.padding(.top, InstallDrawerStyle.logTopPadding)
						.frame(maxHeight: .infinity)
						.transition(.opacity.combined(with: .offset(y: 12)))
				}
				Spacer(minLength: 0)
			}
			.padding(.horizontal, InstallDrawerStyle.horizontalPadding)
			.padding(.top, InstallDrawerStyle.topPadding)
			.padding(.bottom, InstallDrawerStyle.bottomPadding)
			.frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
			.animation(.easeOut(duration: 0.25), value: showsLog)
		}
		.background(InstallDrawerStyle.background.ignoresSafeArea())
		.accessibilityElement(children: .contain)
		.accessibilityHint(Text(String.localized("Hold and drag up for the detailed log")))
	}

	@ViewBuilder
	private func _grabber() -> some View {
		Capsule()
			.fill(InstallDrawerStyle.tertiary)
			.opacity(InstallDrawerStyle.grabberOpacity)
			.frame(width: InstallDrawerStyle.grabberSize.width, height: InstallDrawerStyle.grabberSize.height)
			.padding(.bottom, 4)
	}
}

// MARK: - Header

private struct InstallDrawerHeader: View {
	@ObservedObject var job: InstallJob

	var body: some View {
		HStack(spacing: 14) {
			InstallProgressRing(job: job)
			VStack(alignment: .leading, spacing: 2) {
				Text(job.appName)
					.font(InstallDrawerStyle.nameFont)
					.lineLimit(1)
				_status()
				if let meta = _meta {
					Text(meta)
						.font(InstallDrawerStyle.metaFont)
						.foregroundStyle(InstallDrawerStyle.secondaryText)
						.monospacedDigit()
						.lineLimit(1)
						.truncationMode(.middle)
				}
			}
			.frame(maxWidth: .infinity, alignment: .leading)
		}
	}

	private var _meta: String? {
		let parts = [job.version, job.bundleID].compactMap { $0 }.filter { !$0.isEmpty }
		return parts.isEmpty ? nil : parts.joined(separator: " · ")
	}

	@ViewBuilder
	private func _status() -> some View {
		switch job.outcome {
		case .running:
			let position = job.currentPosition
			let title = job.currentStep?.kind.runningTitle ?? ""
			let step = String.localized("%@ (step %ld of %ld)", arguments: title, position.index, position.count)
			(
				Text(verbatim: "\(Int((job.progress * 100).rounded()))%")
					.font(InstallDrawerStyle.statusEmphasisFont)
					.foregroundColor(InstallDrawerStyle.tint)
				+ Text(" · " + step)
					.font(InstallDrawerStyle.statusFont)
					.foregroundColor(InstallDrawerStyle.secondaryText)
			)
			.monospacedDigit()
			.lineLimit(1)
		case .completed:
			Text(String.localized("Installed · took %@", arguments: _tookText))
				.font(InstallDrawerStyle.statusFont)
				.foregroundStyle(InstallDrawerStyle.ok)
				.lineLimit(1)
		case let .failed(reason):
			let failedStep = job.steps.first(where: { $0.state == .failed })?.kind.title
			let headline = failedStep.map { String.localized("%@ failed", arguments: $0) } ?? String.localized("Failed")
			Text(headline + " · " + reason)
				.font(InstallDrawerStyle.statusFont)
				.foregroundStyle(InstallDrawerStyle.bad)
				.lineLimit(2)
		}
	}

	private var _tookText: String {
		let formatter = DateComponentsFormatter()
		formatter.unitsStyle = .abbreviated
		formatter.allowedUnits = job.elapsed() >= 60 ? [.minute, .second] : [.second]
		return formatter.string(from: max(1, job.elapsed().rounded())) ?? ""
	}
}

// MARK: - Ring

/// The app icon inside a ring that is the job's overall progress.
struct InstallProgressRing: View {
	@ObservedObject var job: InstallJob

	var body: some View {
		ZStack {
			Circle()
				.stroke(InstallDrawerStyle.tint.opacity(InstallDrawerStyle.ringTrackOpacity), lineWidth: InstallDrawerStyle.ringWidth)
			Circle()
				.trim(from: 0, to: _fraction)
				.stroke(_color, style: StrokeStyle(lineWidth: InstallDrawerStyle.ringWidth, lineCap: .round))
				.rotationEffect(.degrees(-90))
				.animation(.easeInOut(duration: 0.35), value: _fraction)
			InstallJobIconView(directory: job.iconDirectory, size: InstallDrawerStyle.iconSize)
		}
		.padding(InstallDrawerStyle.ringWidth / 2)
		.frame(width: InstallDrawerStyle.ringSize, height: InstallDrawerStyle.ringSize)
		.accessibilityLabel(Text(verbatim: "\(Int((job.progress * 100).rounded()))%"))
	}

	private var _fraction: Double {
		job.isCompleted ? 1 : job.progress
	}

	private var _color: Color {
		switch job.outcome {
		case .running: return InstallDrawerStyle.tint
		case .completed: return InstallDrawerStyle.ok
		case .failed: return InstallDrawerStyle.bad
		}
	}
}

/// An app icon from a uuid directory — values only, so a Library row deleted
/// while the drawer is up does not take the icon (or the app) with it.
struct InstallJobIconView: View {
	let directory: URL?
	let size: CGFloat

	@Environment(\.colorScheme) private var _colorScheme
	@StateObject private var _loader = FRAppIconLoader()
	@AppStorage("Feather.userTintColor") private var _tint: String = "#848ef9"
	@AppStorage("Feather.shouldTintIcons") private var _shouldTint: Bool = false
	@AppStorage("Feather.shouldChangeIconsBasedOffStyle") private var _dynamic: Bool = false

	var body: some View {
		Group {
			if let image = _loader.image {
				Image(uiImage: image).appIconStyle(size: size)
			} else {
				Image("App_Unknown").appIconStyle(size: size)
			}
		}
		.task(id: "\(directory?.path ?? "")\(_colorScheme == .dark)\(_tint)\(_shouldTint)\(_dynamic)") {
			guard let directory else { return }
			_loader.load(
				baseURL: directory,
				findsAppInside: true,
				appearance: _colorScheme == .dark ? .dark : .light,
				tint: _tint,
				isTinted: _shouldTint,
				dynamic: _dynamic
			)
		}
	}
}

// MARK: - Buttons

private struct InstallDrawerButtons: View {
	@ObservedObject var job: InstallJob
	let actions: InstallDrawerActions

	var body: some View {
		HStack(spacing: InstallDrawerStyle.buttonSpacing) {
			switch job.outcome {
			case .running:
				if let cancel = actions.cancel {
					_button(.localized("Cancel"), primary: false, action: cancel)
				}
			case .completed:
				_button(.localized("Done"), primary: false, action: actions.done)
				if let open = actions.open {
					_button(.localized("Open"), primary: true, action: open)
				}
			case .failed:
				_button(.localized("Close"), primary: false, action: actions.close)
				if let retry = actions.retry {
					_button(.localized("Retry"), primary: true, action: retry)
				}
			}
		}
		.animation(.easeInOut(duration: 0.2), value: job.outcome)
	}

	private func _button(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Text(title)
				.font(InstallDrawerStyle.buttonFont)
				.foregroundStyle(primary ? Color.white : Color.primary)
				.frame(maxWidth: .infinity, minHeight: InstallDrawerStyle.buttonHeight)
				.background(
					RoundedRectangle(cornerRadius: InstallDrawerStyle.buttonRadius, style: .continuous)
						.fill(primary ? InstallDrawerStyle.tint : InstallDrawerStyle.chip)
				)
				.contentShape(RoundedRectangle(cornerRadius: InstallDrawerStyle.buttonRadius, style: .continuous))
		}
		.buttonStyle(.plain)
	}
}

// MARK: - The automatic pipeline's drawer

/// What the presenter hosts: whatever job the center says the drawer shows.
struct AutoInstallDrawerRoot: View {
	@ObservedObject private var _center = InstallJobCenter.shared

	var body: some View {
		if let job = _center.drawerJob {
			InstallDrawerContent(job: job, actions: _actions(for: job))
				.id(job.id)
		} else {
			InstallDrawerStyle.background.ignoresSafeArea()
		}
	}

	private func _actions(for job: InstallJob) -> InstallDrawerActions {
		InstallDrawerActions(
			cancel: {
				AutoSignManager.shared.cancelDrawerJob(job)
				InstallDrawerPresenter.shared.dismiss(byUser: true)
			},
			done: { InstallDrawerPresenter.shared.dismiss(byUser: true) },
			open: _openAction(for: job),
			close: { InstallDrawerPresenter.shared.dismiss(byUser: true) },
			retry: { AutoSignManager.shared.retryDrawerJob(job) }
		)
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
/// UIKit rather than a root `.sheet`: a SwiftUI sheet attached to the root is
/// silently dropped while another sheet is up, and the pipeline does not know
/// what the user has open. Presented from the top view controller it lands on
/// top of a sheet as well; it waits while an alert is up, while the app is not
/// active, and while the biometric lock is.
@MainActor
final class InstallDrawerPresenter: NSObject, UISheetPresentationControllerDelegate {
	static let shared = InstallDrawerPresenter()

	private static let collapsedID = UISheetPresentationController.Detent.Identifier("batsign.installDrawer.collapsed")
	private static let expandedID = UISheetPresentationController.Detent.Identifier("batsign.installDrawer.expanded")

	private var _host: UIViewController?
	/// Runs (or single jobs) the user swiped away: not brought back on their own.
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
	/// `-drawerdemoexpand`: keep the drawer open at full height so the log can
	/// be looked at without holding it.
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

	/// The host, if it is still presented. Something underneath it can be
	/// dismissed (the sheet it was presented over) and take the drawer with
	/// it without telling the delegate; such a host is forgotten here.
	private func _validatedHost() -> UIViewController? {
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

		let host = UIHostingController(rootView: AutoInstallDrawerRoot())
		host.view.backgroundColor = InstallDrawerStyle.uiBackground
		host.modalPresentationStyle = .pageSheet
		if let sheet = host.sheetPresentationController {
			let collapsed = InstallDrawerStyle.detentValue(for: InstallDrawerStyle.collapsedHeight)
			let expanded = InstallDrawerStyle.detentValue(for: InstallDrawerStyle.expandedHeight)
			sheet.detents = [
				.custom(identifier: Self.collapsedID) { _ in collapsed },
				.custom(identifier: Self.expandedID) { _ in expanded },
			]
			sheet.selectedDetentIdentifier = _holdsOpen ? Self.expandedID : Self.collapsedID
			sheet.prefersGrabberVisible = false
			sheet.preferredCornerRadius = InstallDrawerStyle.cornerRadius
			sheet.prefersScrollingExpandsWhenScrolledToEdge = false
			sheet.delegate = self
		}
		_host = host
		top.present(host, animated: true) { [weak self, weak host] in
			guard let self, let host else { return }
			// Refused — something else was mid-presentation. Try again shortly.
			if host.presentingViewController == nil, self._host === host {
				self._host = nil
				self._scheduleRetry()
			}
		}
	}

	/// Close the drawer from one of its buttons, or because its job is over.
	func dismiss(byUser: Bool) {
		if byUser, let job = InstallJobCenter.shared.drawerJob {
			_dismissedGroups.insert(job.groupID)
		}
		_dismissHost(animated: true)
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
		guard job.isCompleted, _validatedHost() != nil, !_holdsOpen else { return }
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
			if let job = InstallJobCenter.shared.drawerJob, job.isCompleted, _validatedHost() != nil {
				_scheduleAutoDismiss(for: job)
				return
			}
		}
		presentIfPossible()
	}

	private func _scheduleAutoDismiss(for job: InstallJob) {
		_autoDismissTask?.cancel()
		_autoDismissTask = Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: UInt64(InstallDrawerStyle.autoDismissDelay * 1_000_000_000))
			guard !Task.isCancelled, let self,
				  InstallJobCenter.shared.drawerJob === job,
				  let sheet = self._host?.sheetPresentationController,
				  sheet.selectedDetentIdentifier != Self.expandedID else { return }
			self._dismissHost(animated: true)
		}
	}

	private func _dismissHost(animated: Bool) {
		_autoDismissTask?.cancel()
		_autoDismissTask = nil
		guard let host = _host else { return }
		// Never take something presented over the drawer (an outcome alert)
		// down with it: its own handler is what clears it.
		guard host.presentedViewController == nil else { return }
		_host = nil
		if host.presentingViewController != nil {
			host.dismiss(animated: animated)
		}
	}

	private func _scheduleRetry() {
		_retryTask?.cancel()
		_retryTask = Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: 1_000_000_000)
			guard !Task.isCancelled else { return }
			self?.presentIfPossible()
		}
	}

	// MARK: UISheetPresentationControllerDelegate

	func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
		// Swiped down. The install goes on; the drawer stays away for this job.
		if let job = InstallJobCenter.shared.drawerJob {
			_dismissedGroups.insert(job.groupID)
		}
		_autoDismissTask?.cancel()
		_host = nil
	}

	func sheetPresentationControllerDidChangeSelectedDetentIdentifier(_ sheet: UISheetPresentationController) {
		// The log is for while the drawer is held: let go, and it springs back.
		guard sheet.selectedDetentIdentifier == Self.expandedID, !_holdsOpen else { return }
		sheet.animateChanges {
			sheet.selectedDetentIdentifier = Self.collapsedID
		}
	}
}
