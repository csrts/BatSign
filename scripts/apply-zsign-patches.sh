#!/bin/sh
# Applies BatSign's own fixes on top of the Zsign submodule.
#
# Zsign is a third-party submodule we cannot push to, so BatSign keeps its
# fixes as patches in patches/zsign/ and applies them after checkout. Safe to
# run more than once: a patch that is already applied is skipped.
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
for P in "$ROOT"/patches/zsign/*.patch; do
	[ -f "$P" ] || continue
	if git -C "$ROOT/Zsign" apply --reverse --check "$P" >/dev/null 2>&1; then
		echo "zsign: $(basename "$P") already applied"
	elif git -C "$ROOT/Zsign" apply --check "$P" >/dev/null 2>&1; then
		git -C "$ROOT/Zsign" apply --whitespace=nowarn "$P"
		echo "zsign: applied $(basename "$P")"
	else
		echo "zsign: $(basename "$P") does not apply to this Zsign checkout" >&2
		exit 1
	fi
done
