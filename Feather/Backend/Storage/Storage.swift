//
//  Persistence.swift
//  Feather
//
//  Created by samara on 10.04.2025.
//

import CoreData
import Foundation
import OSLog
import UIKit

// MARK: - Storage
final class Storage: ObservableObject {
	static let shared = Storage()
	let container: NSPersistentContainer
	
	private let _name: String = "Feather"

	/// Where the Library is being kept right now.
	enum StoreState {
		/// Not loaded yet: the device has not been unlocked since boot, so the
		/// store file is unreadable. Loaded on `protectedDataDidBecomeAvailable`.
		case deferred
		/// The on-disk store — the only state in which imports are allowed.
		case persistent
		/// The emergency in-memory fallback; nothing written survives the session.
		case inMemory
	}

	private let _stateLock = NSLock()
	private var _storeState: StoreState = .deferred
	private var _unlockObserver: NSObjectProtocol?
	private var _activeObserver: NSObjectProtocol?

	/// Thread-safe; read by the import pipeline from detached tasks.
	private(set) var storeState: StoreState {
		get { _stateLock.lock(); defer { _stateLock.unlock() }; return _storeState }
		set { _stateLock.lock(); _storeState = newValue; _stateLock.unlock() }
	}

	/// Whether an import may write files into the Library. On the in-memory
	/// fallback (or before the store is loaded) the row would vanish with the
	/// session while the files stayed behind as orphans, so imports are refused.
	var canPersistImports: Bool { storeState == .persistent }

	init(inMemory: Bool = false) {
		container = NSPersistentContainer(name: _name)

		if inMemory {
			container.persistentStoreDescriptions.first?.url =
				URL(fileURLWithPath: "/dev/null")
		}
		
		container.persistentStoreDescriptions.first?.shouldMigrateStoreAutomatically = true
		container.persistentStoreDescriptions.first?.shouldInferMappingModelAutomatically = true

		_loadPersistentStoreAggressively()
		container.viewContext.automaticallyMergesChangesFromParent = true
		container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
	}

	var context: NSManagedObjectContext {
		container.viewContext
	}

	/// Run a change against the store on the queue that owns it.
	///
	/// `viewContext` is confined to the main queue and a managed object belongs
	/// to the queue that made it, but the import and signing pipelines run on
	/// detached tasks — so their inserts used to build objects on one thread and
	/// save them from another. Most of the time that works; sometimes it corrupts
	/// the store or takes the process down in the middle of an install, which the
	/// user sees as the app closing for no reason.
	///
	/// Every write goes through here, and the completion runs *after* the write
	/// has been made, so a caller that reports success is reporting something
	/// that actually happened.
	func perform(_ work: @escaping () -> Void, then completion: (() -> Void)? = nil) {
		let run = {
			work()
			completion?()
		}

		if Thread.isMainThread {
			run()
		} else {
			DispatchQueue.main.async(execute: run)
		}
	}

	/// Saves, and returns the error instead of only logging it.
	///
	/// Callers that merely log keep ignoring the result; the import pipeline
	/// uses it, because a save that failed is an app that is *not* in the
	/// Library even though its files on disk say it is — and reporting that as
	/// success is how a download appears to import and is never there.
	@discardableResult
	func saveContext() -> Error? {
		let save: () -> Error? = {
			guard self.context.hasChanges else { return nil }
			guard self._hasLoadedStore else {
				// Never hand Core Data a save with nowhere to write: it throws an
				// Objective-C exception and takes the app down.
				Logger.storage.error("store: save skipped — the Library is not loaded")
				return NSError(
					domain: "BatSign.Storage",
					code: 1,
					userInfo: [NSLocalizedDescriptionKey: String.localized("The library is not available yet. Unlock your device and try again.")]
				)
			}

			do {
				try self.context.save()
				return nil
			} catch {
				// `try?` used to swallow the one error that means the Library no
				// longer matches what is on disk.
				Logger.storage.error(
					"store: save failed — \(error.localizedDescription, privacy: .public)"
				)
				return error
			}
		}

		if Thread.isMainThread {
			return save()
		} else {
			// `viewContext` belongs to the main queue. This used to hop to main
			// and block on a semaphore for the result, which deadlocks the moment
			// main is itself waiting on this thread, and blocks a cooperative
			// thread otherwise. Off-main callers must use `saveContextAsync()`
			// (or `perform`); this path only schedules the save and reports it
			// as not-yet-known.
			Logger.storage.fault("store: saveContext() called off the main thread — use saveContextAsync()")
			DispatchQueue.main.async {
				_ = save()
			}
			return nil
		}
	}

	/// Saves on the main actor and returns the result, from any context.
	@discardableResult
	func saveContextAsync() async -> Error? {
		await MainActor.run { self.saveContext() }
	}
	
	func clearContext<T: NSManagedObject>(request: NSFetchRequest<T>) {
		let deleteRequest = NSBatchDeleteRequest(fetchRequest: (request as? NSFetchRequest<NSFetchRequestResult>)!)
		_ = try? context.execute(deleteRequest)
	}
	
	func countContent<T: NSManagedObject>(for type: T.Type) -> String {
		let request = T.fetchRequest()
		return "\((try? context.count(for: request)) ?? 0)"
	}

	/// Bring the store up, and never take the app down trying.
	///
	/// Two things were wrong with the old version. It destroyed the user's entire
	/// Library on *any* first-load error, including the transient ones — a device
	/// that is locked, a disk that is momentarily full — and if the reload after
	/// that also failed it called `fatalError`, so the app did not open at all.
	/// Data loss on a recoverable error, and a launch crash on an unrecoverable
	/// one, is the worst pair of answers available.
	///
	/// Now: only a store that genuinely cannot be read is destroyed, and a store
	/// that still will not load leaves a running app with an empty Library rather
	/// than no app. An app that opens and says the Library is unavailable is
	/// something the user can act on; a launch crash loop is not.
	private func _loadPersistentStoreAggressively() {
		// Before the first unlock after a reboot the store file is protected and
		// cannot be opened (a background URLSession/BGTask wake does this). That
		// used to fail twice and drop into the in-memory store for the whole
		// session; now a load that *fails* while the device is locked waits for
		// the unlock instead.
		//
		// The load is always attempted first. `isProtectedDataAvailable` is not
		// asked up front: this runs while the app is still being built, before
		// UIKit has an answer, and a premature "unavailable" left the Library
		// with no store at all — the next save then threw and closed the app.
		guard container.persistentStoreCoordinator.persistentStores.isEmpty else { return }

		container.loadPersistentStores { description, error in
			guard let error else {
				self.storeState = description.type == NSInMemoryStoreType ? .inMemory : .persistent
				return
			}

			Logger.storage.error(
				"store: load failed — \(error.localizedDescription, privacy: .public)"
			)

			if Self._isProtectedDataUnavailable() {
				self._deferLoadUntilUnlock()
				return
			}

			if Self._isUnrecoverable(error), let url = description.url {
				self._destroyStore(at: url)
			}

			self.container.loadPersistentStores { secondDescription, secondError in
				guard let secondError else {
					self.storeState = secondDescription.type == NSInMemoryStoreType ? .inMemory : .persistent
					return
				}

				Logger.storage.error(
					"store: still unavailable — \(secondError.localizedDescription, privacy: .public)"
				)

				// Everything the app reads goes through this container, so it has
				// to have somewhere to read from. In memory means the session
				// works and nothing persists, which is visible and harmless; the
				// alternative was not launching.
				let fallback = NSPersistentStoreDescription(
					url: URL(fileURLWithPath: "/dev/null")
				)
				fallback.type = NSInMemoryStoreType
				self.container.persistentStoreDescriptions = [fallback]
				self.storeState = .inMemory

				self.container.loadPersistentStores { _, thirdError in
					if let thirdError {
						Logger.storage.fault(
							"store: in-memory fallback failed — \(thirdError.localizedDescription, privacy: .public)"
						)
					}
				}
			}
		}
	}

	/// Protected data can only be asked about on the main thread; off it the
	/// answer is "available", which is the old behaviour.
	private static func _isProtectedDataUnavailable() -> Bool {
		guard Thread.isMainThread else { return false }
		return MainActor.assumeIsolated {
			!UIApplication.shared.isProtectedDataAvailable
		}
	}

	private func _deferLoadUntilUnlock() {
		storeState = .deferred
		guard _unlockObserver == nil else { return }
		Logger.storage.notice("store: protected data unavailable — load deferred until the device is unlocked")
		_unlockObserver = NotificationCenter.default.addObserver(
			forName: UIApplication.protectedDataDidBecomeAvailableNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			self?._retryDeferredLoad(reason: "device unlocked")
		}
		// Belt and braces: the unlock notification only fires on a *change*. If
		// the data is in fact already readable (or becomes so before the
		// observer is in place) it never comes, so also retry when the app
		// becomes active and once on the next turn of the main queue.
		_activeObserver = NotificationCenter.default.addObserver(
			forName: UIApplication.didBecomeActiveNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			self?._retryDeferredLoad(reason: "app became active")
		}
		DispatchQueue.main.async { [weak self] in
			guard UIApplication.shared.isProtectedDataAvailable else { return }
			self?._retryDeferredLoad(reason: "protected data already available")
		}
	}

	private func _retryDeferredLoad(reason: String) {
		guard storeState == .deferred else { return }
		for observer in [_unlockObserver, _activeObserver].compactMap({ $0 }) {
			NotificationCenter.default.removeObserver(observer)
		}
		_unlockObserver = nil
		_activeObserver = nil
		Logger.storage.notice("store: \(reason, privacy: .public) — loading the Library")
		_loadPersistentStoreAggressively()
		objectWillChange.send()
	}

	/// Whether a save can be attempted at all. Saving through a coordinator
	/// with no store raises an Objective-C exception, which Swift cannot catch.
	private var _hasLoadedStore: Bool {
		!container.persistentStoreCoordinator.persistentStores.isEmpty
	}

	/// Whether a store is damaged rather than merely out of reach.
	///
	/// Destroying a store is the last resort, and these are the codes that
	/// justify it: the model no longer matches the file, or the file is not a
	/// store at all. A busy, locked or full device reports something else, and
	/// for those the data is still good and must be left alone.
	private static func _isUnrecoverable(_ error: Error) -> Bool {
		let codes: Set<Int> = [
			134100, // NSPersistentStoreIncompatibleVersionHashError
			134110, // NSMigrationMissingSourceModelError
			134130  // NSFileReadCorruptFileError — the SQLite file itself is broken
		]
		let ns = error as NSError
		return ns.domain == NSCocoaErrorDomain && codes.contains(ns.code)
	}

	private func _destroyStore(at url: URL?) {
		guard let url else { return }

		let base = url.deletingPathExtension()
		let fm = FileManager.default

		let files = [
			base.appendingPathExtension("sqlite"),
			base.appendingPathExtension("sqlite-wal"),
			base.appendingPathExtension("sqlite-shm")
		]

		for file in files {
			try? fm.removeItem(at: file)
		}
		
		try? FileManager.default.removeFileIfNeeded(at: FileManager.default.signed)
		try? FileManager.default.removeFileIfNeeded(at: FileManager.default.unsigned)
		try? FileManager.default.removeFileIfNeeded(at: FileManager.default.certificates)
		UserDefaults.standard.set(0, forKey: "feather.selectedCert")
	}
}
