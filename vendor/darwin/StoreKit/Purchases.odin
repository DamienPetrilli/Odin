#+build darwin arm64
#+vet tabs style semicolon
package darwin_StoreKit

import NS "core:sys/darwin/Foundation"
foreign import api "swift:StoreKit"

// Earlier systems cannot deliver an offer in a purchase intent.
@(private)
predates_intent_offers :: proc() -> bool {
	major :: 15 when ODIN_PLATFORM_SUBTARGET == .Default else 18
	return !NS.ProcessInfo_isOperatingSystemAtLeastVersion(NS.ProcessInfo_processInfo(), {major, 0, 0})
}

when AVAILABLE {
	Purchase_Option         :: api.Product_PurchaseOption
	Purchase_Option_destroy :: api.Product_PurchaseOption_destroy
	app_account_token       :: api.Product_PurchaseOption_app_account_token

	// Requests Ask to Buy for a sandbox purchase. The caller owns the option.
	simulate_ask_to_buy_in_sandbox :: api.Product_PurchaseOption_simulates_ask_to_buy_in_sandbox

	// StoreKit accepts 1 through 10 units per purchase. The caller owns the option.
	@(require_results)
	purchase_quantity :: proc(units: int) -> (option: Purchase_Option, ok: bool) #optional_ok {
		if units < 1 || units > 10 { return nil, false }
		return api.Product_PurchaseOption_quantity(units)
	}

	// Pass all returned options to purchase. StoreKit checks the server signature during purchase.
	@(require_results)
	promotional_offer_options :: proc(offer_id, compact_jws: string) -> (options: []Purchase_Option, ok: bool) #optional_ok {
		when #defined(api.Product_PurchaseOption_promotional_offer_compact_jws) {
			if offer_id == "" || compact_jws == "" { return nil, false }
			items := api.Product_PurchaseOption_promotional_offer_compact_jws(offer_id, compact_jws) or_return
			if len(items) != 0 { return items, true }
			purchase_options_destroy(items)
		}
		return nil, false
	}

	// Releases an owned options slice and its elements using the allocator that created it.
	purchase_options_destroy :: proc(items: []Purchase_Option, allocator := context.allocator) {
		when #defined(api.Array_Product_PurchaseOption_destroy) {
			api.Array_Product_PurchaseOption_destroy(items, allocator)
		} else {
			for item in items { Purchase_Option_destroy(item) }
			delete(items, allocator)
		}
	}
}

when (ODIN_PLATFORM_SUBTARGET == .Default && ODIN_MINIMUM_OS_VERSION >= 14_04_00) ||
     (ODIN_PLATFORM_SUBTARGET != .Default && ODIN_MINIMUM_OS_VERSION >= 16_04_00) {
	Purchase_Intent         :: api.PurchaseIntent
	Purchase_Intent_copy    :: api.PurchaseIntent_copy
	Purchase_Intent_destroy :: api.PurchaseIntent_destroy

	// The caller owns the product. It can outlive the intent callback.
	Purchase_Intent_product :: api.PurchaseIntent_product

	// Initially zero. Keep the watch at a stable address through on_closed.
	Purchase_Intent_Watch :: struct {
		iterator:  api.PurchaseIntent_PurchaseIntents_AsyncIterator,
		task:      Task,
		next:      ^Purchase_Intent_Watch,
		on_change: proc(^Purchase_Intent_Watch, Purchase_Intent),
		on_closed: proc(^Purchase_Intent_Watch, Listener_End),
		stopping:  bool,
	}

	@(private)
	pending_purchase_intents: ^Purchase_Intent_Watch

	// Start at launch on the main executor. Each intent is borrowed for the callback.
	// A successful start delivers on_closed once, including after a stop inside on_intent.
	@(require_results)
	watch_purchase_intents :: proc(
		watch: ^Purchase_Intent_Watch, on_intent: proc(^Purchase_Intent_Watch, Purchase_Intent),
		on_closed: proc(^Purchase_Intent_Watch, Listener_End),
	) -> bool {
		if watch == nil || watch.iterator != nil || on_intent == nil || on_closed == nil { return false }
		intents := api.PurchaseIntent_intents() or_return
		defer api.PurchaseIntent_PurchaseIntents_destroy(intents)
		iter := api.PurchaseIntent_PurchaseIntents_make_async_iterator(intents) or_return
		watch^ = {iterator = iter, on_change = on_intent, on_closed = on_closed}
		if read_purchase_intent(watch) { return true }
		api.PurchaseIntent_PurchaseIntents_AsyncIterator_destroy(iter)
		watch^ = {}
		return false
	}

	stop_purchase_intent_watch :: proc(watch: ^Purchase_Intent_Watch) {
		stop_watch(watch)
	}

	@(private)
	read_purchase_intent :: proc(watch: ^Purchase_Intent_Watch) -> bool {
		watch.task = api.PurchaseIntent_PurchaseIntents_AsyncIterator_next(watch.iterator, purchase_intent_received) or_return
		watch.next = pending_purchase_intents
		pending_purchase_intents = watch
		return true
	}

	@(private)
	purchase_intent_received :: proc(task: Task, result: Maybe(Purchase_Intent), converted: bool) {
		watch := take_pending_read(&pending_purchase_intents, task)
		deliver_watch_update(
			watch, result, converted, Purchase_Intent_destroy,
			read_purchase_intent, api.PurchaseIntent_PurchaseIntents_AsyncIterator_destroy,
		)
	}

	// A regular intent returns nil, true. Pass a present option to purchase and
	// destroy it after starting the call. An unreadable offer fails the read.
	@(require_results)
	purchase_intent_option :: proc(intent: Purchase_Intent) -> (option: Maybe(Purchase_Option), ok: bool) {
		if intent == nil { return nil, false }
		when #defined(api.PurchaseIntent_offer) || #defined(api.PurchaseIntent_offer_if_available) {
			when #defined(api.PurchaseIntent_offer) {
				read_offer := api.PurchaseIntent_offer
			} else {
				read_offer := api.PurchaseIntent_offer_if_available()
				if read_offer == nil { return nil, predates_intent_offers() }
			}
			item := read_offer(intent) or_return
			defer api.Optional_Product_SubscriptionOffer_destroy(item)
			offer, offered := item.?
			if !offered { return nil, true }
			kind := api.Product_SubscriptionOffer_type(offer) or_return
			defer api.Product_SubscriptionOffer_OfferType_destroy(kind)
			code := api.Product_SubscriptionOffer_OfferType_raw_value(kind) or_return
			defer delete(code)
			when #defined(api.Product_PurchaseOption_win_back_offer) {
				read_type := api.Product_SubscriptionOffer_OfferType_win_back
				make_option := api.Product_PurchaseOption_win_back_offer
			} else {
				read_type := api.Product_SubscriptionOffer_OfferType_win_back_if_available()
				make_option := api.Product_PurchaseOption_win_back_offer_if_available()
				if read_type == nil || make_option == nil { return nil, false }
			}
			win_back := read_type() or_return
			defer api.Product_SubscriptionOffer_OfferType_destroy(win_back)
			expected := api.Product_SubscriptionOffer_OfferType_raw_value(win_back) or_return
			defer delete(expected)
			if code != expected { return nil, false }
			value := make_option(offer) or_return
			return value, true
		} else {
			return nil, predates_intent_offers()
		}
	}
}
