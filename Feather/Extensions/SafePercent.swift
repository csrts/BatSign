//
//  SafePercent.swift
//  Feather
//

import Foundation

/// A 0…100 integer percentage for a 0…1 fraction, safe for any input.
///
/// `Int(progress * 100)` traps when `progress` is NaN or infinite, which an
/// unpack or zip callback can produce (0/0 before totals are known). Non-finite
/// values become 0; everything else is clamped to 0…100 before conversion.
@inline(__always)
func safePercent(_ fraction: Double, rounded: Bool = false) -> Int {
	guard fraction.isFinite else { return 0 }
	let scaled = min(max(fraction, 0), 1) * 100
	return Int(rounded ? scaled.rounded() : scaled)
}
