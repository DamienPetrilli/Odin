#+build darwin:ios arm64
#+vet tabs style semicolon
package darwin_StoreKit

foreign import api "swift:StoreKit"

@(private)
AVAILABLE :: ODIN_MINIMUM_OS_VERSION >= 15_00_00

when AVAILABLE {
	purchase :: api.Product_purchase
	when ODIN_MINIMUM_OS_VERSION >= 16_00_00 {
		present_offer_code_sheet :: api.AppStore_present_offer_code_redeem_sheet_in_
	}
	// Present Apple's subscription management sheet in the caller's window scene.
	when ODIN_MINIMUM_OS_VERSION >= 17_00_00 {
		manage_subscriptions :: proc{
			api.AppStore_show_manage_subscriptions_in_,
			api.AppStore_show_manage_subscriptions_in__subscription_group_id,
		}
	} else {
		manage_subscriptions :: api.AppStore_show_manage_subscriptions_in_
	}
	when ODIN_MINIMUM_OS_VERSION >= 18_02_00 {
		purchase_confirm_in :: api.Product_purchase_confirm_in_options
	}
} else {
	#panic("StoreKit requires -minimum-os-version:15.0 or later on iOS")
}
