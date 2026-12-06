//
//  FRAppIconView.swift
//  Feather
//
//  Created by samara on 18.04.2025.
//

import SwiftUI

enum FRIconAppearance: Int {
	case light = 0
	case dark = 1
}

final class FRIconCache {
	static let shared = FRIconCache()
	private init() {}

	private let cache = NSCache<NSString, UIImage>()

	private func key(url: URL, appearance: FRIconAppearance, tint: String, isTinted: Bool, dynamic: Bool) -> NSString {
		"\(url.path)#\(appearance.rawValue)#\(tint)#\(isTinted)#\(dynamic)" as NSString
	}

	func image(for url: URL, appearance: FRIconAppearance, tint: String, isTinted: Bool, dynamic: Bool) -> UIImage? {
		cache.object(forKey: key(url: url, appearance: appearance, tint: tint, isTinted: isTinted, dynamic: dynamic))
	}

	func insert(_ image: UIImage, for url: URL, appearance: FRIconAppearance, tint: String, isTinted: Bool, dynamic: Bool) {
		cache.setObject(image, forKey: key(url: url, appearance: appearance, tint: tint, isTinted: isTinted, dynamic: dynamic))
	}

	func invalidateAll() {
		cache.removeAllObjects()
	}
}

@MainActor
final class FRAppIconLoader: ObservableObject {
	@Published var image: UIImage?
	private var task: Task<Void, Never>?

	/// - Parameters:
	///   - baseURL: The bundle itself, or (with `findsAppInside`) the app's uuid
	///     directory, whose `.app` is located off the main thread — that lookup
	///     is a directory listing and used to run on main for every icon.
	func load(baseURL: URL, findsAppInside: Bool, appearance: FRIconAppearance, tint: String, isTinted: Bool, dynamic: Bool) {
		if let cached = FRIconCache.shared.image(for: baseURL, appearance: appearance, tint: tint, isTinted: isTinted, dynamic: dynamic) {
			self.image = cached
			return
		}

		task?.cancel()
		// UIKit is read here, on the main actor; the renderer only gets values.
		let scale = UIScreen.main.scale
		let systemStyle = UIScreen.main.traitCollection.userInterfaceStyle
		task = Task {
			let generated = await Task.detached(priority: .userInitiated) { () -> UIImage? in
				let bundleURL = findsAppInside
					? FileManager.default.getPath(in: baseURL, for: "app")
					: baseURL
				guard let bundleURL else { return nil }
				return iconTest(bundleURL, scale, systemStyle)
			}.value

			guard !Task.isCancelled else { return }

			if let generated {
				FRIconCache.shared.insert(generated, for: baseURL, appearance: appearance, tint: tint, isTinted: isTinted, dynamic: dynamic)
				self.image = generated
			}
		}
	}

	func cancel() {
		task?.cancel()
	}
}

struct FRAppIconView: View {
	private let app: AppInfoPresentable?
	private let size: CGFloat

	@Environment(\.colorScheme) private var colorScheme
	@StateObject private var loader = FRAppIconLoader()
	
	@AppStorage("Feather.userTintColor") private var selectedColorHex: String = "#848ef9"
	@AppStorage("Feather.shouldTintIcons") private var shouldTintIcons: Bool = false
	@AppStorage("Feather.shouldChangeIconsBasedOffStyle") private var shouldChangeIconsBasedOffStyle: Bool = false
	
	init(app: AppInfoPresentable? = nil, size: CGFloat = 87) {
		self.app = app
		self.size = size
	}

	private var appearance: FRIconAppearance {
		colorScheme == .dark ? .dark : .light
	}

	var body: some View {
		Group {
			if let image = loader.image {
				Image(uiImage: image)
					.appIconStyle(size: size)
			} else {
				Image("App_Unknown")
					.appIconStyle(size: size)
			}
		}
		.task(id: "\(appearance.rawValue)\(selectedColorHex)\(shouldTintIcons)\(shouldChangeIconsBasedOffStyle)") {
			_load()
		}
		.onDisappear {
			loader.cancel()
		}
	}
	
	private func _load() {
		let baseURL: URL
		let findsAppInside: Bool

		if let app {
			// Only the uuid directory here (no file system access); the `.app`
			// inside it is found by the loader off the main thread.
			guard let url = Storage.shared.getUuidDirectory(for: app) else { return }
			baseURL = url
			findsAppInside = true
		} else {
			baseURL = Bundle.main.bundleURL
			findsAppInside = false
		}

		loader.load(
			baseURL: baseURL,
			findsAppInside: findsAppInside,
			appearance: appearance,
			tint: selectedColorHex,
			isTinted: shouldTintIcons,
			dynamic: shouldChangeIconsBasedOffStyle
		)
	}

}
