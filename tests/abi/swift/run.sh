#!/usr/bin/env bash
set -eu

here=$(cd "$(dirname "$0")" && pwd)
: "${ODIN:=$here/../../../odin}"

odin_target=(-target:darwin_arm64 -minimum-os-version:15.0)
sdk=${1:-macosx}
case "$sdk" in
	macosx)
		triple=arm64-apple-macosx15.0
		;;
	iphoneos)
		triple=arm64-apple-ios15.0
		odin_target+=(-subtarget:iphone)
		;;
	iphonesimulator)
		triple=arm64-apple-ios15.0-simulator
		odin_target+=(-subtarget:iphonesimulator)
		;;
	*)
		echo "Unsupported Swift ABI test SDK: $sdk" >&2
		exit 1
		;;
esac

case "${2:-debug}" in
	debug)
		odin_opt=(-debug -o:none)
		swift_opt=(-g -Onone)
		;;
	release)
		odin_opt=(-o:speed)
		swift_opt=(-O)
		;;
	*)
		echo "Expected debug or release" >&2
		exit 1
		;;
esac

build=$(mktemp -d "${TMPDIR:-/tmp}/odin-swift-abi.XXXXXXXX")
trap 'rm -rf -- "$build"' EXIT

if [[ ${2:-debug} == debug ]]; then
	storekit=(build "$here/storekit.odin" -file -vet -vet-tabs -strict-style -vet-style -warnings-as-errors)
	"$ODIN" "${storekit[@]}" "${odin_target[@]}" -out:"$build/storekit"
	if [[ "$sdk" == macosx ]]; then
		if xcrun --sdk macosx --show-sdk-version | awk -F. '{ exit !($1 > 15 || ($1 == 15 && $2 >= 2)) }'; then
			"$ODIN" "${storekit[@]}" -target:darwin_arm64 -minimum-os-version:15.2 -out:"$build/storekit-window"
		fi
		package="$here/../../../vendor/darwin/StoreKit"
		"$ODIN" test "$package" "${odin_target[@]}" -out:"$build/storekit-tests"
		"$ODIN" doc "$package" "${odin_target[@]}" > "$build/storekit.txt"
		grep -Eq '[[:space:]]products :: proc\(' "$build/storekit.txt"
		grep -Eq '[[:space:]]finish :: proc\(' "$build/storekit.txt"
		"$ODIN" doc "$package" "${odin_target[@]}" -all-packages -doc-format -out:"$build/storekit-doc"
		"$ODIN" run "$here/storekit_doc.odin" -file -out:"$build/check-doc" -- "$build/storekit-doc.odin-doc"
	fi
	if [[ "$sdk" == macosx ]] && xcrun --sdk iphonesimulator --show-sdk-path >/dev/null 2>&1; then
		"$ODIN" "${storekit[@]}" -target:darwin_arm64 -subtarget:iphonesimulator \
			-minimum-os-version:15.0 -out:"$build/storekit-simulator"
		# Both newer entry points must remain optional in a binary that runs on iOS 15.
		if xcrun --sdk iphonesimulator --show-sdk-version | awk -F. '{ exit !($1 > 18 || ($1 == 18 && $2 >= 4)) }'; then
			xcrun nm -m "$build/storekit-simulator" | xcrun swift-demangle > "$build/storekit-linkage"
			for query in all currentEntitlements; do
				grep -Fq "weak external static StoreKit.Transaction.$query(for:" "$build/storekit-linkage"
			done
			grep -Fq 'weak external StoreKit.Product.SubscriptionInfo.RenewalInfo.eligibleWinBackOfferIDs.getter' "$build/storekit-linkage"
			grep -Fq 'weak external StoreKit.Product.SubscriptionInfo.winBackOffers.getter' "$build/storekit-linkage"
			"$ODIN" "${storekit[@]}" -target:darwin_arm64 -subtarget:iphonesimulator \
				-minimum-os-version:16.4 -out:"$build/storekit-intents"
			xcrun nm -m "$build/storekit-intents" | xcrun swift-demangle > "$build/intent-linkage"
			grep -Fq 'weak external StoreKit.PurchaseIntent.offer.getter' "$build/intent-linkage"
			grep -Fq 'weak external static StoreKit.Product.PurchaseOption.winBackOffer(' "$build/intent-linkage"
			grep -Fq 'weak external static StoreKit.Product.SubscriptionOffer.OfferType.winBack.getter' "$build/intent-linkage"
		fi
		xcrun nm -ju "$build/storekit-simulator" > "$build/storekit-imports"
		grep -Fxq '_swift_getTypeByMangledNameInContext' "$build/storekit-imports"
		if grep -Fxq '_swift_getTypeByMangledNameInContext2' "$build/storekit-imports"; then
			echo "The iOS 15 Swift runtime has no signed-descriptor metadata lookup" >&2
			exit 1
		fi
	fi
fi

swiftc=(xcrun --sdk "$sdk" swiftc -target "$triple" -swift-version 6 -warnings-as-errors
	-module-cache-path "${TMPDIR:-/tmp}/odin-swift-module-cache" "${swift_opt[@]}")
"${swiftc[@]}" -parse-as-library -enable-library-evolution -module-name SwiftABIFixture \
	-emit-object -o "$build/Fixture.o" -emit-module-path "$build/SwiftABIFixture.swiftmodule" "$here/Fixture.swift"

cp "$here/exports.odin" "$build/exports.odin"
"$ODIN" build "$build/exports.odin" -file -no-entry-point -build-mode:obj -use-single-module \
	-vet -vet-tabs -strict-style -vet-style -warnings-as-errors -disallow-do \
	"${odin_target[@]}" "${odin_opt[@]}" -out:"$build/exports.o"

"${swiftc[@]}" -I "$build" "$here/main.swift" "$build/Fixture.o" "$build/exports.o" -o "$build/abi"

cp "$here/async.odin" "$build/async.odin"
"$ODIN" build "$build/async.odin" -file -build-mode:obj -use-single-module \
	-vet -vet-tabs -strict-style -vet-style -warnings-as-errors -disallow-do \
	"${odin_target[@]}" "${odin_opt[@]}" -out:"$build/async.o"
"${swiftc[@]}" -framework CoreFoundation "$build/Fixture.o" "$build/async.o" -o "$build/async"
xcrun nm -m "$build/async" > "$build/async-symbols"
grep -Eq 'weak external _swift_task_enqueueTaskOnExecutor ' "$build/async-symbols"
grep -Eq 'external _swift_task_enqueue ' "$build/async-symbols"
ODIN="$ODIN" bash "$here/strings/run.sh" "$sdk" "${2:-debug}"
ODIN="$ODIN" bash "$here/import/run.sh" "$sdk" "${2:-debug}"
ODIN="$ODIN" bash "$here/export/run.sh" "$sdk" "${2:-debug}"
if [[ "$sdk" != macosx ]]; then
	echo "Swift ABI fixture linked for $sdk"
	exit 0
fi

"$build/abi"
"$build/async"
if [[ "${2:-debug}" == debug ]]; then
	ODIN="$ODIN" bash "$here/import/cache.sh"
	ODIN="$ODIN" bash "$here/import/modules.sh"
	ODIN="$ODIN" bash "$here/export/publication.sh"
fi

check_invalid() {
	local target=$1
	shift
	if "$ODIN" check "$here/invalid.odin" -file -no-entry-point -max-error-count:100 "-target:$target" > "$build/invalid.log" 2>&1; then
		echo "Expected invalid Swift ABI declarations to fail on $target" >&2
		return 1
	fi
	local diagnostic
	for diagnostic in "$@"; do
		if ! grep -Fq -- "$diagnostic" "$build/invalid.log"; then
			cat "$build/invalid.log" >&2
			echo "Missing diagnostic: $diagnostic" >&2
			return 1
		fi
	done
}

check_invalid darwin_arm64 \
	'Unsupported parameter type for the "swift" calling convention' \
	"'#by_ptr' cannot be used with the \"swift\" calling convention" \
	'Unsupported result type for the "swift" calling convention' \
	'The "swift" calling convention requires a fixed, non-polymorphic procedure' \
	'Multiple Swift results require numeric or Bool scalars' \
	"'#swift_error' requires a final ^rawptr output after Swift self on a synchronous foreign procedure" \
	'in_local_slot: ^' \
	'in_callback_slot: ^' \
	'before_self_slot: ^' \
	'without_self_slot: ^' \
	'wrong_type_slot: ^' \
	'without_adjacent_self_slot: ^' \
	'in_async_slot: ^' \
	'Nested_Arg ::' \
	'Packed_Arg ::' \
	'Empty_Arg ::' \
	'Narrow_Arg ::' \
	'Leading_Byte ::' \
	'Multiple_Bytes ::' \
	'Byte_Only ::' \
	'Indirect_Tag ::' \
	'Indirect_Tag_Result ::' \
	'String_Slice ::' \
	'Nested_Slice ::' \
	'Slice_Result ::' \
	'Odin_Callback ::' \
	'C_Callback ::' \
	'C_Callback_Result ::' \
	'The "swift/async" calling convention requires a fixed procedure with an async context and no result' \
	'Swift ABI parameter attributes require distinct pointer parameters on a Swift procedure' \
	"'#swift_async' requires the \"swift/async\" calling convention" \
	"'#swift_result' requires the first parameter of a synchronous Swift procedure with no result" \
	"A Swift async procedure must be called with '#must_tail' from a Swift async procedure" \
	'plain: proc "swift" (receiver: rawptr) = f' \
	'The calling conventions differ between the procedure signature types'
check_invalid linux_arm64 'The "swift" calling convention is only supported on Darwin arm64'
echo "Swift ABI tests passed"
