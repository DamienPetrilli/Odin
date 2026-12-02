#+build darwin arm64
#+vet tabs style semicolon
package darwin_StoreKit

import "core:mem"
import "core:sync"
import swift "core:sys/darwin/Swift"
foreign import api "swift:StoreKit"

when AVAILABLE {
	Subscription_Status              :: api.Product_SubscriptionInfo_Status
	Subscription_Status_destroy      :: api.Product_SubscriptionInfo_Status_destroy
	Subscription_Status_transaction  :: api.Product_SubscriptionInfo_Status_transaction
	Subscription_Status_renewal_info :: api.Product_SubscriptionInfo_Status_renewal_info
	subscription_statuses            :: api.Product_SubscriptionInfo_status_for_
	subscription_statuses_destroy    :: api.Array_Product_SubscriptionInfo_Status_destroy

	// Look up one transaction on iOS 18.4 or macOS 15.4 and later. The
	// completion owns the error and any present status. An empty result is valid.
	@(require_results)
	subscription_status :: proc(transaction_id: u64, completion: proc(Task, Maybe(Subscription_Status), Error)) -> (task: Task, ok: bool) #optional_ok {
		when #defined(api.Product_SubscriptionInfo_status_transaction_id) {
			return api.Product_SubscriptionInfo_status_transaction_id(transaction_id, completion)
		} else when #defined(api.Product_SubscriptionInfo_status_transaction_id_if_available) {
			lookup := api.Product_SubscriptionInfo_status_transaction_id_if_available()
			if lookup != nil { return lookup(transaction_id, completion) }
		}
		return nil, false
	}

	// Zero-initialize and keep at a stable address through on_closed.
	Subscription_Watch :: struct {
		iterator:  api.Product_SubscriptionInfo_Status_Statuses_AsyncIterator,
		task:      Task,
		next:      ^Subscription_Watch,
		on_change: proc(^Subscription_Watch, Subscription_Status),
		on_closed: proc(^Subscription_Watch, Listener_End),
		stopping:  bool,
	}

	@(private)
	pending_subscriptions: ^Subscription_Watch

	// Start on the main executor. Each change borrows a status until on_change
	// returns. Query subscription_statuses separately for the initial group state.
	@(require_results)
	watch_subscriptions :: proc(
		watch: ^Subscription_Watch, on_change: proc(^Subscription_Watch, Subscription_Status),
		on_closed: proc(^Subscription_Watch, Listener_End),
	) -> bool {
		if watch == nil || watch.iterator != nil || on_change == nil || on_closed == nil { return false }
		updates := api.Product_SubscriptionInfo_Status_updates() or_return
		defer api.Product_SubscriptionInfo_Status_Statuses_destroy(updates)
		iter := api.Product_SubscriptionInfo_Status_Statuses_make_async_iterator(updates) or_return
		watch^ = {iterator = iter, on_change = on_change, on_closed = on_closed}
		if read_subscription(watch) { return true }
		api.Product_SubscriptionInfo_Status_Statuses_AsyncIterator_destroy(iter)
		watch^ = {}
		return false
	}

	// Safe inside on_change. A successful start delivers on_closed once.
	stop_subscription_watch :: proc(watch: ^Subscription_Watch) {
		stop_watch(watch)
	}

	@(private)
	read_subscription :: proc(watch: ^Subscription_Watch) -> bool {
		watch.task = api.Product_SubscriptionInfo_Status_Statuses_AsyncIterator_next(watch.iterator, subscription_changed) or_return
		watch.next = pending_subscriptions
		pending_subscriptions = watch
		return true
	}

	@(private)
	subscription_changed :: proc(task: Task, result: Maybe(Subscription_Status), converted: bool) {
		watch := take_pending_read(&pending_subscriptions, task)
		deliver_watch_update(
			watch, result, converted, api.Product_SubscriptionInfo_Status_destroy,
			read_subscription, api.Product_SubscriptionInfo_Status_Statuses_AsyncIterator_destroy,
		)
	}

	@(private)
	subscription_group_text :: proc(product: Product, get: type_of(api.Product_SubscriptionInfo_subscription_group_id)) -> (text: string, ok: bool) #optional_ok {
		if product == nil { return }
		caller := context.allocator
		buffer: [512]byte = ---
		arena := mem.Arena{data = buffer[:]}
		allocators := [2]mem.Allocator{swift.value_arena_allocator(&arena), caller}
		for scratch in allocators {
			context.allocator = scratch
			info := api.Product_subscription(product) or_continue
			defer api.Optional_Product_SubscriptionInfo_destroy(info)
			value := info.? or_return
			context.allocator = caller
			return get(value)
		}
		return
	}

	// The caller owns the returned string.
	@(require_results)
	subscription_group_id :: proc(product: Product) -> (id: string, ok: bool) #optional_ok {
		return subscription_group_text(product, api.Product_SubscriptionInfo_subscription_group_id)
	}

	// The caller owns the localized name. StoreKit may supply an empty name.
	@(require_results)
	subscription_group_display_name :: proc(product: Product) -> (name: string, ok: bool) #optional_ok {
		when #defined(api.Product_SubscriptionInfo_group_display_name) {
			return subscription_group_text(product, api.Product_SubscriptionInfo_group_display_name)
		} else {
			get := api.Product_SubscriptionInfo_group_display_name_if_available()
			if get == nil { return "", false }
			return subscription_group_text(product, get)
		}
	}

	// Level 1 is the highest service level within a subscription group.
	// StoreKit can report zero when the rank is unavailable.
	@(require_results)
	subscription_group_level :: proc(product: Product) -> (level: int, ok: bool) #optional_ok {
		if product == nil { return 0, false }
		when #defined(api.Product_SubscriptionInfo_group_level) {
			get := api.Product_SubscriptionInfo_group_level
		} else {
			get := api.Product_SubscriptionInfo_group_level_if_available()
			if get == nil { return 0, false }
		}
		buffer: [512]byte = ---
		arena := mem.Arena{data = buffer[:]}
		allocators := [2]mem.Allocator{swift.value_arena_allocator(&arena), context.allocator}
		for scratch in allocators {
			context.allocator = scratch
			info := api.Product_subscription(product) or_continue
			defer api.Optional_Product_SubscriptionInfo_destroy(info)
			value := info.? or_return
			rank := get(value)
			if rank <= 0 { return 0, false }
			return rank, true
		}
		return 0, false
	}

	Subscription_Unit :: enum { Unknown, Day, Week, Month, Year }

	Billing_Interval :: struct {
		count: int,
		unit:  Subscription_Unit,
	}

	// The catalog's calendar interval. Returns false for products without
	// subscription information. The returned value owns no Swift storage.
	@(require_results)
	Product_subscription_period :: proc(product: Product) -> (interval: Billing_Interval, ok: bool) #optional_ok {
		if product == nil { return {}, false }
		info := api.Product_subscription(product) or_return
		defer api.Optional_Product_SubscriptionInfo_destroy(info)
		subscription := info.? or_return
		period := api.Product_SubscriptionInfo_subscription_period(subscription) or_return
		defer api.Product_SubscriptionPeriod_destroy(period)
		return billing_interval(period)
	}

	@(private)
	billing_interval :: proc(period: api.Product_SubscriptionPeriod) -> (interval: Billing_Interval, ok: bool) #optional_ok {
		unit := api.Product_SubscriptionPeriod_unit(period) or_return
		defer api.Product_SubscriptionPeriod_Unit_destroy(unit)
		interval.count = api.Product_SubscriptionPeriod_value(period)
		switch _ in unit {
		case api.Product_SubscriptionPeriod_Unit_Day:     interval.unit = .Day
		case api.Product_SubscriptionPeriod_Unit_Week:    interval.unit = .Week
		case api.Product_SubscriptionPeriod_Unit_Month:   interval.unit = .Month
		case api.Product_SubscriptionPeriod_Unit_Year:    interval.unit = .Year
		case api.Product_SubscriptionPeriod_Unit_Unknown: interval.unit = .Unknown
		}
		return interval, true
	}

	Offer_Payment_Mode :: enum { Unknown, Free_Trial, Pay_As_You_Go, Pay_Up_Front }

	Offer_Terms :: struct {
		mode:          Offer_Payment_Mode,
		period:        Billing_Interval,
		period_count:  int,
		price:         Decimal,
		display_price: string,
	}

	Introductory_Offer :: distinct Offer_Terms

	Promotional_Offer :: struct {
		id: string,
		using terms: Offer_Terms,
	}

	@(private)
	read_offer_terms :: proc(value: api.Product_SubscriptionOffer) -> (terms: Offer_Terms, ok: bool) #optional_ok {
		caller := context.allocator
		buffer: [512]byte = ---
		arena := mem.Arena{data = buffer[:]}
		allocators := [2]mem.Allocator{swift.value_arena_allocator(&arena), caller}
		for scratch in allocators {
			context.allocator = scratch
			mode := api.Product_SubscriptionOffer_payment_mode(value) or_continue
			defer api.Product_SubscriptionOffer_PaymentMode_destroy(mode)
			code := api.Product_SubscriptionOffer_PaymentMode_raw_value(mode) or_continue
			defer delete(code, scratch)
			switch code {
			case "FreeTrial":  terms.mode = .Free_Trial
			case "PayAsYouGo": terms.mode = .Pay_As_You_Go
			case "PayUpFront": terms.mode = .Pay_Up_Front
			}
			period := api.Product_SubscriptionOffer_period(value) or_continue
			defer api.Product_SubscriptionPeriod_destroy(period)
			terms.period = billing_interval(period) or_continue
			terms.period_count = api.Product_SubscriptionOffer_period_count(value)
			terms.price = api.Product_SubscriptionOffer_price(value) or_continue
			context.allocator = caller
			terms.display_price = api.Product_SubscriptionOffer_display_price(value) or_return
			return terms, true
		}
		return {}, false
	}

	// Checks the customer once for the whole subscription group.
	eligible_for_intro_offer :: api.Product_SubscriptionInfo_is_eligible_for_intro_offer_for_

	// A successful empty result means the product has no introductory offer.
	// The caller owns a present offer's display_price.
	@(require_results)
	Product_introductory_offer :: proc(product: Product) -> (offer: Maybe(Introductory_Offer), ok: bool) #optional_ok {
		if product == nil { return nil, false }
		// Swift controls the temporary layouts. Retry with the caller's allocator
		// if a larger layout no longer fits. Only display_price escapes.
		caller := context.allocator
		buffer: [1024]byte = ---
		arena := mem.Arena{data = buffer[:]}
		allocators := [2]mem.Allocator{mem.arena_allocator(&arena), caller}
		for scratch in allocators {
			context.allocator = scratch
			info := api.Product_subscription(product) or_continue
			defer api.Optional_Product_SubscriptionInfo_destroy(info)
			subscription, is_subscription := info.?
			if !is_subscription { return nil, true }
			item := api.Product_SubscriptionInfo_introductory_offer(subscription) or_continue
			defer api.Optional_Product_SubscriptionOffer_destroy(item)
			value, present := item.?
			if !present { return nil, true }

			context.allocator = caller
			terms := read_offer_terms(value) or_return
			return Introductory_Offer(terms), true
		}
		return nil, false
	}

	// A product without promotional offers returns an empty slice and true.
	// The caller owns the slice and both strings in each offer.
	@(require_results)
	Product_promotional_offers :: proc(product: Product) -> (offers: []Promotional_Offer, ok: bool) #optional_ok {
		if product == nil { return nil, false }
		caller := context.allocator
		buffer: [1024]byte = ---
		arena := mem.Arena{data = buffer[:]}
		allocators := [2]mem.Allocator{swift.value_arena_allocator(&arena), caller}
		for scratch in allocators {
			context.allocator = scratch
			info := api.Product_subscription(product) or_continue
			defer api.Optional_Product_SubscriptionInfo_destroy(info)
			subscription, present := info.?
			if !present { return nil, true }
			values := api.Product_SubscriptionInfo_promotional_offers(subscription) or_continue
			if len(values) == 0 {
				delete(values, scratch)
				return nil, true
			}
			defer api.Array_Product_SubscriptionOffer_destroy(values, scratch)
			context.allocator = caller
			items, err := make([]Promotional_Offer, len(values))
			if err != nil || raw_data(items) == nil { return nil, false }
			defer if !ok { promotional_offers_destroy(items, caller) }
			for value, i in values {
				id := api.Product_SubscriptionOffer_id(value) or_return
				items[i].id = id.? or_return
				if items[i].id == "" { return nil, false }
				items[i].terms = read_offer_terms(value) or_return
			}
			return items, true
		}
		return nil, false
	}

	promotional_offers_destroy :: proc(offers: []Promotional_Offer, allocator := context.allocator) {
		for offer in offers {
			delete(offer.id, allocator)
			delete(offer.display_price, allocator)
		}
		delete(offers, allocator)
	}

	Subscription_State :: enum {
		Unknown, Subscribed, Expired, Billing_Retry, Grace_Period, Revoked,
	}

	// StoreKit records consent for the next renewal in signed renewal info.
	Price_Increase_Status :: enum u8 { None, Pending, Agreed }

	Subscription_Period :: struct {
		transaction_id:   u64,
		original_id:      u64,
		state:            Subscription_State,
		will_renew:       bool,
		in_billing_retry: bool,
		price_increase:   Price_Increase_Status,
		starts_at:        swift.Date,
		paid_until:       swift.Date,
		access_until:     Maybe(swift.Date),
	}

	@(private)
	renewal_state :: proc(status: Subscription_Status) -> (state: Subscription_State, ok: bool) #optional_ok {
		native := api.Product_SubscriptionInfo_Status_state(status) or_return
		defer api.Product_SubscriptionInfo_RenewalState_destroy(native)
		raw := api.Product_SubscriptionInfo_RenewalState_raw_value(native)
		// Cache only the integer from each immutable Swift constant. Zero is
		// read again if it is a valid raw value on a future runtime.
		@(static) raw_values: [Subscription_State]int
		getters := [Subscription_State]type_of(api.Product_SubscriptionInfo_RenewalState_subscribed) {
			.Unknown       = nil,
			.Subscribed    = api.Product_SubscriptionInfo_RenewalState_subscribed,
			.Expired       = api.Product_SubscriptionInfo_RenewalState_expired,
			.Billing_Retry = api.Product_SubscriptionInfo_RenewalState_in_billing_retry_period,
			.Grace_Period  = api.Product_SubscriptionInfo_RenewalState_in_grace_period,
			.Revoked       = api.Product_SubscriptionInfo_RenewalState_revoked,
		}
		for get, kind in getters {
			if get == nil { continue }
			code := sync.atomic_load_explicit(&raw_values[kind], .Relaxed)
			if code == 0 {
				known := get() or_return
				defer api.Product_SubscriptionInfo_RenewalState_destroy(known)
				code = api.Product_SubscriptionInfo_RenewalState_raw_value(known)
				sync.atomic_store_explicit(&raw_values[kind], code, .Relaxed)
			}
			if raw == code { return kind, true }
		}
		return .Unknown, true
	}

	// Read the current product and renewal preference from signed renewal info.
	// The caller owns each returned string. A nil preference means no renewal.
	@(require_results)
	subscription_products :: proc(status: Subscription_Status) -> (current: string, renewal: Maybe(string), ok: bool) {
		if status == nil { return "", nil, false }
		result := Subscription_Status_renewal_info(status) or_return
		defer Renewal_Verification_destroy(result)
		info := result.(Verified_Renewal) or_return
		id := api.Product_SubscriptionInfo_RenewalInfo_current_product_id(info.value) or_return
		preference, converted := api.Product_SubscriptionInfo_RenewalInfo_auto_renew_preference(info.value)
		if !converted {
			delete(id)
			return "", nil, false
		}
		return id, preference, true
	}

	// Borrow a status and verify both signed values. The result owns no storage.
	@(require_results)
	subscription_period :: proc(status: Subscription_Status) -> (period: Subscription_Period, ok: bool) #optional_ok {
		value, err := read_subscription_period(status)
		return value, err == .None
	}

	Subscription_Read_Error   :: enum { None, Unverified, Unavailable }
	Subscription_Period_Error :: Subscription_Read_Error

	Renewal_Verification         :: api.VerificationResult_Product_SubscriptionInfo_RenewalInfo
	Renewal_Verification_copy    :: api.VerificationResult_Product_SubscriptionInfo_RenewalInfo_copy
	Renewal_Verification_destroy :: api.VerificationResult_Product_SubscriptionInfo_RenewalInfo_destroy
	Verified_Renewal             :: api.VerificationResult_Product_SubscriptionInfo_RenewalInfo_Verified
	Unverified_Renewal           :: api.VerificationResult_Product_SubscriptionInfo_RenewalInfo_Unverified

	// Each successful read returns independent Odin storage. The signature
	// applies to signed_data, the encoded header and payload joined by a dot.
	Renewal_Verification_jws            :: api.VerificationResult_Product_SubscriptionInfo_RenewalInfo_jws_representation
	Renewal_Verification_header_data    :: api.VerificationResult_Product_SubscriptionInfo_RenewalInfo_header_data
	Renewal_Verification_payload_data   :: api.VerificationResult_Product_SubscriptionInfo_RenewalInfo_payload_data
	Renewal_Verification_signature_data :: api.VerificationResult_Product_SubscriptionInfo_RenewalInfo_signature_data
	Renewal_Verification_signed_data    :: api.VerificationResult_Product_SubscriptionInfo_RenewalInfo_signed_data
	Renewal_Verification_signed_date    :: api.VerificationResult_Product_SubscriptionInfo_RenewalInfo_signed_date
	Renewal_Verification_device_verification       :: api.VerificationResult_Product_SubscriptionInfo_RenewalInfo_device_verification
	Renewal_Verification_device_verification_nonce :: api.VerificationResult_Product_SubscriptionInfo_RenewalInfo_device_verification_nonce

	// A Verified_Renewal borrows its value until the verification is destroyed.
	Renewal_Info                         :: api.Product_SubscriptionInfo_RenewalInfo
	Renewal_Info_copy                    :: api.Product_SubscriptionInfo_RenewalInfo_copy
	Renewal_Info_destroy                 :: api.Product_SubscriptionInfo_RenewalInfo_destroy
	Renewal_Info_original_transaction_id :: api.Product_SubscriptionInfo_RenewalInfo_original_transaction_id
	Renewal_Info_json_representation     :: api.Product_SubscriptionInfo_RenewalInfo_json_representation

	// StoreKit may sign new integer codes. Absence and EXPIRATION_UNKNOWN are distinct.
	Expiration_Reason :: distinct int
	EXPIRATION_AUTO_RENEW_DISABLED         :: Expiration_Reason(1)
	EXPIRATION_BILLING_ERROR               :: Expiration_Reason(2)
	EXPIRATION_PRICE_INCREASE_NOT_ACCEPTED :: Expiration_Reason(3)
	EXPIRATION_PRODUCT_UNAVAILABLE         :: Expiration_Reason(4)
	EXPIRATION_UNKNOWN                     :: Expiration_Reason(5)

	@(require_results)
	Renewal_Info_expiration_reason :: proc(info: Renewal_Info) -> (reason: Maybe(Expiration_Reason), ok: bool) #optional_ok {
		if info == nil { return nil, false }
		buffer: [128]byte = ---
		arena := mem.Arena{data = buffer[:]}
		allocators := [2]mem.Allocator{swift.value_arena_allocator(&arena), context.allocator}
		for scratch in allocators {
			context.allocator = scratch
			native := api.Product_SubscriptionInfo_RenewalInfo_expiration_reason(info) or_continue
			defer api.Optional_Product_SubscriptionInfo_RenewalInfo_ExpirationReason_destroy(native)
			if value, present := native.?; present {
				return Expiration_Reason(api.Product_SubscriptionInfo_RenewalInfo_ExpirationReason_raw_value(value)), true
			}
			return nil, true
		}
		return nil, false
	}

	// Borrow the status and return the verified renewal as an owned Odin string.
	@(require_results)
	verified_renewal_jws :: proc(status: Subscription_Status) -> (signed: string, err: Subscription_Read_Error) {
		if status == nil { return "", .Unavailable }
		caller := context.allocator
		buffer: [1024]byte = ---
		arena := mem.Arena{data = buffer[:]}
		allocators := [2]mem.Allocator{swift.value_arena_allocator(&arena), caller}
		for scratch in allocators {
			context.allocator = scratch
			item := Subscription_Status_renewal_info(status) or_continue
			defer Renewal_Verification_destroy(item)
			switch _ in item {
			case Verified_Renewal:
				context.allocator = caller
				value, copied := Renewal_Verification_jws(item)
				if copied { return value, .None }
			case Unverified_Renewal:
				return "", .Unverified
			case:
			}
			return "", .Unavailable
		}
		return "", .Unavailable
	}

	// Unverified means StoreKit could not verify the transaction or renewal
	// information. Unavailable means Odin could not read the status.
	@(require_results)
	read_subscription_period :: proc(status: Subscription_Status) -> (period: Subscription_Period, err: Subscription_Period_Error) {
		if status == nil { return {}, .Unavailable }
		// Both signed values are consumed before returning the scalar snapshot.
		// Swift supplies their layouts. Larger layouts use the caller's allocator.
		{
			buffer: [3 * 1024]byte = ---
			arena := mem.Arena{data = buffer[:]}
			context.allocator = swift.value_arena_allocator(&arena)
			period, err = subscription_period_from_status(status)
			if err != .Unavailable { return }
		}
		return subscription_period_from_status(status)
	}

	@(private)
	subscription_period_from_status :: proc(status: Subscription_Status) -> (Subscription_Period, Subscription_Period_Error) {
		tx_result, read := api.Product_SubscriptionInfo_Status_transaction(status)
		if !read { return {}, .Unavailable }
		defer Verification_destroy(tx_result)
		tx, verified := tx_result.(Verified)
		if !verified {
			_, rejected := tx_result.(Unverified)
			return {}, .Unverified if rejected else .Unavailable
		}
		renewal_result, read_renewal := Subscription_Status_renewal_info(status)
		if !read_renewal { return {}, .Unavailable }
		defer Renewal_Verification_destroy(renewal_result)
		info, verified_renewal := renewal_result.(Verified_Renewal)
		if !verified_renewal {
			_, rejected := renewal_result.(Unverified_Renewal)
			return {}, .Unverified if rejected else .Unavailable
		}
		p, ok := period_from_verified(status, tx.value, info.value)
		return p, .None if ok else .Unavailable
	}

	@(private)
	period_from_verified :: proc(status: Subscription_Status, tx: Transaction, renewal: api.Product_SubscriptionInfo_RenewalInfo) -> (period: Subscription_Period, ok: bool) #optional_ok {
		expiry := Transaction_expiration_date(tx) or_return
		paid_until := expiry.? or_return
		starts_at := Transaction_purchase_date(tx) or_return
		state := renewal_state(status) or_return
		revoked := Transaction_revocation_date(tx) or_return
		period = {
			transaction_id   = Transaction_id(tx),
			original_id      = api.Transaction_original_id(tx),
			state            = state,
			will_renew       = api.Product_SubscriptionInfo_RenewalInfo_will_auto_renew(renewal),
			in_billing_retry = api.Product_SubscriptionInfo_RenewalInfo_is_in_billing_retry(renewal),
			starts_at        = starts_at,
			paid_until       = paid_until,
		}
		switch api.Product_SubscriptionInfo_RenewalInfo_price_increase_status(renewal) {
		case .NoIncreasePending: period.price_increase = .None
		case .Pending:           period.price_increase = .Pending
		case .Agreed:            period.price_increase = .Agreed
		}
		if revoked == nil && !api.Transaction_is_upgraded(tx) {
			#partial switch state {
			case .Subscribed:   period.access_until = paid_until
			case .Grace_Period: period.access_until = api.Product_SubscriptionInfo_RenewalInfo_grace_period_expiration_date(renewal) or_return
			}
		}
		return period, true
	}

	// Check on each access and refresh StoreKit at the deadline. Disabling
	// auto-renewal affects the next charge and preserves the current paid term.
	subscription_active :: proc{subscription_active_now, subscription_active_at}

	@(private)
	subscription_active_now :: proc(period: Subscription_Period) -> bool {
		return subscription_active_at(period, current_store_date())
	}

	@(private)
	subscription_active_at :: proc(period: Subscription_Period, now: swift.Date) -> bool {
		end := period.access_until.? or_return
		return period.starts_at <= now && now < end
	}
}
