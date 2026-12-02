#+build darwin arm64
#+vet tabs style semicolon
package darwin_StoreKit

foreign import api "swift:StoreKit"

when AVAILABLE {
	can_make_payments :: api.AppStore_can_make_payments
	restore           :: api.AppStore_sync
}

when (ODIN_PLATFORM_SUBTARGET == .Default && ODIN_MINIMUM_OS_VERSION >= 13_00_00) ||
     (ODIN_PLATFORM_SUBTARGET != .Default && ODIN_MINIMUM_OS_VERSION >= 16_00_00) {
	// Both calls deliver an owned verification and error to the completion.
	// StoreKit keeps the shared transaction up to date. A customer-initiated
	// refresh may prompt the customer to authenticate with the App Store.
	app_transaction         :: api.AppTransaction_shared
	refresh_app_transaction :: api.AppTransaction_refresh

	App_Verification         :: api.VerificationResult_AppTransaction
	App_Verification_copy    :: api.VerificationResult_AppTransaction_copy
	App_Verification_destroy :: api.VerificationResult_AppTransaction_destroy
	Verified_App             :: api.VerificationResult_AppTransaction_Verified
	Unverified_App           :: api.VerificationResult_AppTransaction_Unverified

	// The caller owns each returned string or byte slice.
	App_Verification_jws            :: api.VerificationResult_AppTransaction_jws_representation
	App_Verification_header_data    :: api.VerificationResult_AppTransaction_header_data
	App_Verification_payload_data   :: api.VerificationResult_AppTransaction_payload_data
	App_Verification_signature_data :: api.VerificationResult_AppTransaction_signature_data
	App_Verification_signed_data    :: api.VerificationResult_AppTransaction_signed_data

	// A Verified_App borrows its value from the verification. Copy the
	// transaction to keep it through a later call, or keep just the fields needed.
	App_Transaction         :: api.AppTransaction
	App_Transaction_copy    :: api.AppTransaction_copy
	App_Transaction_destroy :: api.AppTransaction_destroy

	App_Transaction_app_id               :: api.AppTransaction_app_id
	App_Transaction_app_version_id       :: api.AppTransaction_app_version_id
	App_Transaction_app_version          :: api.AppTransaction_app_version
	App_Transaction_original_app_version :: api.AppTransaction_original_app_version
	App_Transaction_bundle_id            :: api.AppTransaction_bundle_id

	App_Transaction_original_purchase_date :: api.AppTransaction_original_purchase_date
	App_Transaction_preorder_date          :: api.AppTransaction_preorder_date
	App_Transaction_signed_date            :: api.AppTransaction_signed_date

	App_Transaction_json_representation       :: api.AppTransaction_json_representation
	App_Transaction_device_verification       :: api.AppTransaction_device_verification
	App_Transaction_device_verification_nonce :: api.AppTransaction_device_verification_nonce

	// Older SDKs predate the back-deployed transaction ID getter.
	@(require_results)
	App_Transaction_id :: proc(tx: App_Transaction) -> (id: string, ok: bool) #optional_ok {
		when #defined(api.AppTransaction_app_transaction_id) {
			if tx != nil { return api.AppTransaction_app_transaction_id(tx) }
		}
		return "", false
	}

	// Return the signed environment's original string, including future values.
	@(require_results)
	App_Transaction_environment :: proc(tx: App_Transaction) -> (code: string, ok: bool) #optional_ok {
		if tx == nil { return "", false }
		native := api.AppTransaction_environment(tx) or_return
		defer api.AppStore_Environment_destroy(native)
		return api.AppStore_Environment_raw_value(native)
	}

	// Preserve the original platform recorded on the purchase, even if the
	// customer is now running the app on another platform.
	@(require_results)
	App_Transaction_original_platform :: proc(tx: App_Transaction) -> (code: string, ok: bool) #optional_ok {
		if tx == nil { return "", false }
		when #defined(api.AppTransaction_original_platform) {
			platform := api.AppTransaction_original_platform(tx) or_return
			defer api.AppStore_Platform_destroy(platform)
			return api.AppStore_Platform_raw_value(platform)
		} else when #defined(api.AppTransaction_original_platform_string_representation) {
			return api.AppTransaction_original_platform_string_representation(tx)
		} else {
			return "", false
		}
	}
}
