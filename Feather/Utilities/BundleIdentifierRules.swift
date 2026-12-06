//
//  BundleIdentifierRules.swift
//  Feather
//
//  Bundle ID replacement rules (exact, `*` wildcard, regex) and the
//  provisioning-profile prefix that every signed bundle must carry.
//

import Foundation

enum BundleIdentifierRules {

	// MARK: - Replacement rules

	/// Applies the user's replacement rules (Settings → Signing Options →
	/// Identifiers) to `identifier` and returns the first match, or nil.
	///
	/// A rule's key can be written three ways, tried in this order:
	/// - exact text: `com.foo.app` → only that identifier;
	/// - regex: `re:^com\.foo\.(.*)$` or `/^com\.foo\.(.*)$/`, the value is a
	///   template that can use `$1`, `$2`…;
	/// - wildcard: any key containing `*`, where `*` matches any run of
	///   characters. Each `*` in the value is filled with what the matching `*`
	///   in the key captured, in order (`$1`, `$2`… also work).
	/// Exact keys always win, so existing rules keep working unchanged.
	static func replacement(for identifier: String, rules: [String: String]) -> String? {
		if let exact = rules[identifier] {
			return exact
		}

		// Stable order, so the same rules always give the same answer.
		for key in rules.keys.sorted() {
			guard let template = rules[key] else { continue }

			if let pattern = regexPattern(from: key) {
				if let result = _applyRegex(pattern, template: template, to: identifier) {
					return result
				}
			} else if key.contains("*") {
				if let result = _applyWildcard(key, template: template, to: identifier) {
					return result
				}
			}
		}
		return nil
	}

	/// The regex inside a `re:…` or `/…/` key, or nil for any other key.
	static func regexPattern(from key: String) -> String? {
		if key.hasPrefix("re:") {
			let pattern = String(key.dropFirst(3))
			return pattern.isEmpty ? nil : pattern
		}
		if key.count > 2, key.hasPrefix("/"), key.hasSuffix("/") {
			return String(key.dropFirst().dropLast())
		}
		return nil
	}

	private static func _applyRegex(_ pattern: String, template: String, to identifier: String) -> String? {
		guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
		let range = NSRange(identifier.startIndex..., in: identifier)
		guard regex.firstMatch(in: identifier, range: range) != nil else { return nil }
		let result = regex.stringByReplacingMatches(in: identifier, range: range, withTemplate: template)
		return result.isEmpty ? nil : result
	}

	private static func _applyWildcard(_ key: String, template: String, to identifier: String) -> String? {
		// `*` → a capture group; everything else is literal. Anchored, so the
		// wildcard rule describes the whole identifier.
		let parts = key.components(separatedBy: "*").map(NSRegularExpression.escapedPattern(for:))
		let pattern = "^" + parts.joined(separator: "(.*)") + "$"
		guard
			let regex = try? NSRegularExpression(pattern: pattern),
			let match = regex.firstMatch(in: identifier, range: NSRange(identifier.startIndex..., in: identifier))
		else {
			return nil
		}

		var captures: [String] = []
		for index in 1..<match.numberOfRanges {
			if let range = Range(match.range(at: index), in: identifier) {
				captures.append(String(identifier[range]))
			} else {
				captures.append("")
			}
		}

		// `$1`…`$n` first, then each `*` in turn.
		var result = template
		for (index, capture) in captures.enumerated().reversed() {
			result = result.replacingOccurrences(of: "$\(index + 1)", with: capture)
		}
		var next = 0
		var filled = ""
		for character in result {
			if character == "*" {
				filled += next < captures.count ? captures[next] : ""
				next += 1
			} else {
				filled.append(character)
			}
		}
		return filled.isEmpty ? nil : filled
	}

	// MARK: - Provisioning profile prefix

	/// The prefix a wildcard profile requires, e.g. `com.dev.` for a profile
	/// whose `application-identifier` is `88PMTKV88R.com.dev.*`.
	///
	/// Nil for an explicit profile (no trailing `.*`) and for a full wildcard
	/// (`TEAMID.*`), which accept their identifiers as they are.
	static func requiredPrefix(from profile: Certificate?) -> String? {
		guard let entitlements = profile?.Entitlements else { return nil }
		let raw = (entitlements["application-identifier"]?.value as? String)
			?? (entitlements["com.apple.application-identifier"]?.value as? String)
		guard let applicationIdentifier = raw else { return nil }
		return requiredPrefix(fromApplicationIdentifier: applicationIdentifier, teamIDs: profile?.TeamIdentifier ?? [])
	}

	/// `88PMTKV88R.com.dev.*` → `com.dev.`
	static func requiredPrefix(fromApplicationIdentifier applicationIdentifier: String, teamIDs: [String] = []) -> String? {
		var bundlePattern = applicationIdentifier

		// Strip `<TeamID>.` — the profile's own team ID when it is there, else
		// the first component (the App ID prefix is always one component).
		if let team = teamIDs.first(where: { bundlePattern.hasPrefix($0 + ".") }) {
			bundlePattern = String(bundlePattern.dropFirst(team.count + 1))
		} else if let dot = bundlePattern.firstIndex(of: ".") {
			bundlePattern = String(bundlePattern[bundlePattern.index(after: dot)...])
		} else {
			return nil
		}

		guard bundlePattern.hasSuffix(".*") else { return nil }
		let prefix = String(bundlePattern.dropLast()) // keeps the trailing "."
		return prefix.count > 1 ? prefix : nil
	}

	/// `identifier` unchanged when it already carries `prefix`, otherwise
	/// `prefix + identifier`.
	static func applying(prefix: String?, to identifier: String) -> String {
		guard let prefix, !prefix.isEmpty, !identifier.hasPrefix(prefix) else {
			return identifier
		}
		return prefix + identifier
	}
}
