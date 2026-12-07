//
//  WSLockView.swift
//  Feather
//
//  Biometric lock screen.
//

import SwiftUI
import LocalAuthentication

struct WSLockView: View {
	let onUnlock: () -> Void

	@State private var _isAuthenticating = false
	/// One automatic prompt per trip to the foreground. The Face ID sheet itself
	/// makes the scene inactive and active again, so without this a cancelled
	/// prompt would immediately ask again, forever. The Unlock button still works.
	@State private var _didAutoPrompt = false

	var body: some View {
		ZStack {
			BS.screen
				.ignoresSafeArea()

			VStack(spacing: 18) {
				Image(systemName: "lock.shield.fill")
					.font(.system(size: 56, weight: .light))
					.foregroundStyle(.tint)

				Text("BatSign Locked")
					.font(.title2.weight(.bold))

				Text("Unlock to continue.")
					.font(.subheadline)
					.foregroundStyle(.secondary)

				Button {
					_authenticate()
				} label: {
					HStack(spacing: 8) {
						Image(systemName: "faceid")
						Text("Unlock")
							.font(.headline)
					}
					.foregroundStyle(.white)
					.padding(.horizontal, 32)
					.frame(minHeight: 50)
					.background(
						RoundedRectangle(cornerRadius: 16, style: .continuous)
							.fill(.tint)
					)
				}
				.buttonStyle(.plain)
				.padding(.top, 8)
				.disabled(_isAuthenticating)
			}
			.padding(32)
		}
		// Face ID only shows its own sheet for an app that is active and in front.
		// Asking from `onAppear` on a cold start or on the way back from the app
		// switcher — while the scene is still inactive — is what sent people
		// straight to the passcode screen. So ask when the scene is active.
		// The application's own notifications rather than SwiftUI's
		// `scenePhase`: this view lives in `BSLockWindow`'s hosting controller,
		// outside the SwiftUI scene, where `scenePhase` is not kept up to date.
		.onAppear {
			if UIApplication.shared.applicationState == .active { _autoPrompt() }
		}
		.onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
			_autoPrompt()
		}
		.onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
			_didAutoPrompt = false
		}
	}

	private func _autoPrompt() {
		guard !_didAutoPrompt else { return }
		_didAutoPrompt = true
		// One run loop later, so the cover is on screen before the sheet asks.
		DispatchQueue.main.async { _authenticate() }
	}

	private func _authenticate() {
		guard !_isAuthenticating else { return }

		let context = LAContext()
		var error: NSError?

		// Check the hardware first. With Face ID / Touch ID enrolled and allowed,
		// `.deviceOwnerAuthentication` shows the biometric prompt first and keeps
		// the passcode only as its fallback. Without biometrics it is the passcode.
		let hasBiometrics = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
		if !hasBiometrics {
			error = nil
			guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return }
		}

		_isAuthenticating = true
		context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: .localized("Unlock BatSign")) { success, _ in
			DispatchQueue.main.async {
				_isAuthenticating = false
				if success {
					onUnlock()
				}
			}
		}
	}
}

// MARK: - Grace interval

/// How long BatSign may sit in the background before coming back to it asks
/// for Face ID again.
///
/// Stored in seconds under `BatSign.lockInterval`; a value that is not one of
/// these falls back to the default.
enum BSLockInterval: Int, CaseIterable, Identifiable {
	case immediately = 0
	case oneMinute = 60
	case fiveMinutes = 300
	case fifteenMinutes = 900
	case oneHour = 3600

	static let storageKey = "BatSign.lockInterval"
	static let `default`: BSLockInterval = .oneMinute

	var id: Int { rawValue }

	var title: String {
		switch self {
		case .immediately: return "Immediately"
		case .oneMinute: return "After 1 minute"
		case .fiveMinutes: return "After 5 minutes"
		case .fifteenMinutes: return "After 15 minutes"
		case .oneHour: return "After 1 hour"
		}
	}

	init(storedValue: Int) {
		self = BSLockInterval(rawValue: storedValue) ?? .default
	}
}

/// The moment the app last went to the background, on a clock the user cannot
/// wind.
///
/// Kept in memory only, on purpose: a process the system killed while it was
/// away comes back through a cold start, and a cold start always locks.
///
/// The clock is `CLOCK_MONOTONIC`. On Darwin that one keeps counting while the
/// device sleeps (it is `mach_continuous_time`; `CLOCK_UPTIME_RAW` is the one
/// that stops), and it is not moved by changing the date and time in Settings —
/// so neither a locked phone left on the desk nor a clock set back an hour
/// shortens the wait.
@MainActor
enum BSLockClock {
	private static var _backgroundedAt: UInt64?

	static func now() -> UInt64 {
		clock_gettime_nsec_np(CLOCK_MONOTONIC)
	}

	/// Remembers when the app left. The first departure counts, so a second
	/// background notification without an `.active` in between cannot restart
	/// the wait.
	static func markBackgrounded() {
		if _backgroundedAt == nil {
			_backgroundedAt = now()
		}
	}

	/// Whether coming back now needs the lock, and forgets the departure.
	///
	/// No recorded departure means there is nothing to measure (the lock was
	/// off when the app left), so no lock is asked for here.
	static func consumeShouldLock(after interval: BSLockInterval) -> Bool {
		guard let at = _backgroundedAt else { return false }
		_backgroundedAt = nil
		let current = now()
		// A clock that somehow reads earlier than the mark is not trusted.
		guard current >= at else { return true }
		let elapsed = Double(current - at) / 1_000_000_000
		return elapsed >= Double(interval.rawValue)
	}

	static func reset() {
		_backgroundedAt = nil
	}
}

// MARK: - App switcher cover

/// A plain cover laid over every window while the app is in the background.
///
/// With a grace interval the lock screen no longer goes up the moment the app
/// leaves, so without this the app switcher's snapshot would show whatever was
/// on screen. It sits on the window itself, above any sheet that is open.
@MainActor
enum BSPrivacyCover {
	private static let _tag = 0x0B47_5C0E

	static func show() {
		for window in _windows() where window.viewWithTag(_tag) == nil {
			let cover = UIView(frame: window.bounds)
			cover.tag = _tag
			cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			cover.backgroundColor = UIColor(BS.screen)

			let icon = UIImageView(image: UIImage(systemName: "lock.shield.fill"))
			icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 56, weight: .light)
			icon.tintColor = window.tintColor
			icon.translatesAutoresizingMaskIntoConstraints = false
			cover.addSubview(icon)
			NSLayoutConstraint.activate([
				icon.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
				icon.centerYAnchor.constraint(equalTo: cover.centerYAnchor)
			])

			window.addSubview(cover)
		}
	}

	/// Takes the cover down. Called on return to the foreground only after the
	/// lock window, if one is needed, is already visible.
	static func hide() {
		for window in _windows() {
			window.viewWithTag(_tag)?.removeFromSuperview()
		}
	}

	private static func _windows() -> [UIWindow] {
		UIApplication.shared.connectedScenes
			.compactMap { $0 as? UIWindowScene }
			.flatMap { $0.windows }
	}
}

// MARK: - Lock window

/// The lock screen, in a window of its own above everything the app shows.
///
/// A `fullScreenCover` from the root cannot be presented while a sheet is up,
/// so the lock could silently fail to appear. A separate window at
/// `.alert + 1` is above every sheet, alert and cover in the app's own windows,
/// and becomes visible synchronously — there is no presentation to wait for.
@MainActor
enum BSLockWindow {
	private static var _window: UIWindow?

	static var isShowing: Bool { _window != nil }

	static func show() {
		guard _window == nil else { return }
		let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
		guard let scene = scenes.first(where: { $0.activationState == .foregroundActive })
			?? scenes.first(where: { $0.activationState == .foregroundInactive })
			?? scenes.first
		else { return }

		// The automatic install drawer is presented from the top view
		// controller, which would now be this window's: it is taken down and
		// held back until the unlock, so it never covers or steals the lock.
		InstallDrawerPresenter.shared.isSuppressed = true

		// A keyboard left up by a sheet's text field lives in a window above
		// this one; put it away so nothing is typed into what is hidden.
		UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)

		let host = UIHostingController(
			rootView: WSLockView(onUnlock: { BSLockWindow.hide() })
				.tint(BS.accent)
		)
		host.view.backgroundColor = UIColor(BS.screen)

		let window = UIWindow(windowScene: scene)
		window.windowLevel = .alert + 1
		window.rootViewController = host
		window.tintColor = UIColor(BS.accent)
		// The user's appearance choice, as the app's own windows carry it.
		window.overrideUserInterfaceStyle = UIUserInterfaceStyle(
			rawValue: UserDefaults.standard.integer(forKey: "Feather.userInterfaceStyle")
		) ?? .unspecified
		window.makeKeyAndVisible()
		_window = window
	}

	static func hide() {
		guard let window = _window else { return }
		let scene = window.windowScene
		window.isHidden = true
		window.rootViewController = nil
		_window = nil
		// Hand key status back to the app's own window.
		scene?.windows.first(where: { $0.windowLevel == .normal && !$0.isHidden })?.makeKey()
		// Key status is back with the app's window, so the drawer (if its job
		// is still running) is presented there again.
		InstallDrawerPresenter.shared.isSuppressed = false
	}
}
