#+build darwin:ios arm64
#+vet tabs style semicolon
package darwin_StoreKit

import UI "vendor:darwin/UIKit"
foreign import api "swift:StoreKit"

@(private)
AVAILABLE :: ODIN_MINIMUM_OS_VERSION >= 15_00_00

when AVAILABLE {
	purchase :: api.Product_purchase
	when ODIN_MINIMUM_OS_VERSION >= 16_00_00 {
		present_offer_code_sheet :: api.AppStore_present_offer_code_redeem_sheet_in_
	} else {
		@(require_results)
		present_offer_code_sheet :: proc(in_: ^UI.WindowScene, completion: proc(Task, Error)) -> (task: Task, ok: bool) #optional_ok {
			when #defined(api.AppStore_present_offer_code_redeem_sheet_in_if_available) {
				show := api.AppStore_present_offer_code_redeem_sheet_in_if_available()
				if show != nil { return show(in_, completion) }
			}
			return nil, false
		}
	}
	// Present Apple's subscription management sheet in the caller's window scene.
	when ODIN_MINIMUM_OS_VERSION >= 17_00_00 {
		manage_subscriptions :: proc{
			api.AppStore_show_manage_subscriptions_in_,
			api.AppStore_show_manage_subscriptions_in__subscription_group_id,
		}
	} else {
		manage_subscriptions :: proc{api.AppStore_show_manage_subscriptions_in_, manage_subscription_group}
		@(private, require_results)
		manage_subscription_group :: proc(in_: ^UI.WindowScene, subscription_group_id: string, completion: proc(Task, Error)) -> (task: Task, ok: bool) #optional_ok {
			when #defined(api.AppStore_show_manage_subscriptions_in__subscription_group_id_if_available) {
				show := api.AppStore_show_manage_subscriptions_in__subscription_group_id_if_available()
				if show != nil { return show(in_, subscription_group_id, completion) }
			}
			return nil, false
		}
	}
	when ODIN_MINIMUM_OS_VERSION >= 18_02_00 {
		purchase_confirm_in :: api.Product_purchase_confirm_in_options
	} else {
		purchase_confirm_in :: proc{purchase_in_controller, purchase_in_controller_with_options}

		@(private, require_results)
		purchase_in_controller :: proc(receiver: Product, confirm_in: ^UI.ViewController, completion: proc(Task, Purchase_Result, Error)) -> (task: Task, ok: bool) #optional_ok {
			return purchase_in_controller_with_options(receiver, confirm_in, nil, completion)
		}

		@(private, require_results)
		purchase_in_controller_with_options :: proc(receiver: Product, confirm_in: ^UI.ViewController, options: []Purchase_Option, completion: proc(Task, Purchase_Result, Error)) -> (task: Task, ok: bool) #optional_ok {
			when #defined(api.Product_purchase_confirm_in_options_if_available) {
				buy := api.Product_purchase_confirm_in_options_if_available()
				if buy != nil { return buy(receiver, confirm_in, options, completion) }
			}
			return nil, false
		}
	}
} else {
	#panic("StoreKit requires -minimum-os-version:15.0 or later on iOS")
}
