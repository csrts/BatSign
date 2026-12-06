//
//  ProgressThrottle.swift
//  Feather
//

import Foundation
import QuartzCore

/// Decides which progress callbacks are worth a trip to the main thread.
///
/// Download, unzip and zip callbacks arrive hundreds to thousands of times a
/// second; each one used to hop to main and invalidate every view observing
/// the download manager. A value is let through when enough time has passed
/// *or* it moved far enough, and always when it is the first or the final one,
/// so the last state shown is never stale. Thread-safe.
final class ProgressThrottle: @unchecked Sendable {
	private let _lock = NSLock()
	private var _lastTime: CFTimeInterval = 0
	private var _lastValue: Double = .nan
	private let _interval: CFTimeInterval
	private let _delta: Double

	/// - Parameters:
	///   - interval: Minimum seconds between emitted values.
	///   - delta: A change at least this large is emitted regardless of time.
	init(interval: CFTimeInterval = 0.25, delta: Double = .infinity) {
		_interval = interval
		_delta = delta
	}

	func shouldEmit(_ value: Double, isFinal: Bool = false) -> Bool {
		let now = CACurrentMediaTime()
		_lock.lock()
		defer { _lock.unlock() }
		let isFirst = _lastValue.isNaN
		let complete = isFinal || value >= 1
		guard isFirst
			|| complete
			|| now - _lastTime >= _interval
			|| abs(value - _lastValue) >= _delta
		else {
			return false
		}
		_lastTime = now
		_lastValue = value
		return true
	}
}
