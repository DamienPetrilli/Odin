#+build darwin arm64
#+vet tabs style semicolon
package darwin_StoreKit

@(require)
import "core:mem"
@(require)
import "core:strings"
@(require)
import swift "core:sys/darwin/Swift"
foreign import api "swift:StoreKit"

when AVAILABLE {
	Win_Back_Offer :: struct {
		id:     string,
		option: Purchase_Option,
		using terms: Offer_Terms,
	}

	win_back_offer_destroy :: proc(offer: Win_Back_Offer, allocator := context.allocator) {
		Purchase_Option_destroy(offer.option)
		delete(offer.id, allocator)
		delete(offer.display_price, allocator)
	}

	// Select the highest-ranked eligible offer available on this product.
	// An empty match succeeds. The caller owns a present offer through cleanup.
	@(require_results)
	preferred_win_back_offer :: proc(product: Product, status: Subscription_Status) -> (offer: Maybe(Win_Back_Offer), err: Subscription_Read_Error) {
		if product == nil || status == nil { return nil, .Unavailable }
		when #defined(api.Product_SubscriptionInfo_win_back_offers) || #defined(api.Product_SubscriptionInfo_win_back_offers_if_available) {
			when #defined(api.Product_SubscriptionInfo_win_back_offers) {
				read_ids := api.Product_SubscriptionInfo_RenewalInfo_eligible_win_back_offer_ids
				read_offers := api.Product_SubscriptionInfo_win_back_offers
				make_option := api.Product_PurchaseOption_win_back_offer
			} else {
				read_ids := api.Product_SubscriptionInfo_RenewalInfo_eligible_win_back_offer_ids_if_available()
				read_offers := api.Product_SubscriptionInfo_win_back_offers_if_available()
				make_option := api.Product_PurchaseOption_win_back_offer_if_available()
				if read_ids == nil || read_offers == nil || make_option == nil { return nil, .Unavailable }
			}
			caller := context.allocator
			buffer: [3 * 1024]byte = ---
			arena := mem.Arena{data = buffer[:]}
			allocators := [2]mem.Allocator{swift.value_arena_allocator(&arena), caller}
			for scratch in allocators {
				context.allocator = scratch
				renewal := Subscription_Status_renewal_info(status) or_continue
				defer Renewal_Verification_destroy(renewal, scratch)
				info, verified := renewal.(Verified_Renewal)
				if !verified {
					_, rejected := renewal.(Unverified_Renewal)
					return nil, .Unverified if rejected else .Unavailable
				}
				tx := Subscription_Status_transaction(status) or_continue
				defer Verification_destroy(tx, scratch)
				signed, trusted := tx.(Verified)
				if !trusted {
					_, rejected := tx.(Unverified)
					return nil, .Unverified if rejected else .Unavailable
				}
				ids := read_ids(info.value) or_continue
				defer {
					for id in ids { delete(id, scratch) }
					delete(ids, scratch)
				}
				if len(ids) == 0 { return nil, .None }
				sub := api.Product_subscription(product) or_continue
				defer api.Optional_Product_SubscriptionInfo_destroy(sub, scratch)
				subscription, present := sub.?
				if !present { return nil, .None }
				group := api.Product_SubscriptionInfo_subscription_group_id(subscription) or_continue
				defer delete(group, scratch)
				signed_group := api.Transaction_subscription_group_id(signed.value) or_continue
				defer api.Optional_String_destroy(signed_group, scratch)
				group_id, has_group := signed_group.?
				if !has_group || group_id != group { return nil, .None }
				values := read_offers(subscription) or_continue
				defer api.Array_Product_SubscriptionOffer_destroy(values, scratch)
				value, id := ranked_win_back_offer(ids, values) or_continue
				if value == nil { return nil, .None }

				context.allocator = caller
				terms, priced := read_offer_terms(value)
				if !priced { return nil, .Unavailable }
				defer if err != .None { delete(terms.display_price, caller) }
				owned_id, alloc_err := strings.clone(id, caller)
				if alloc_err != nil { return nil, .Unavailable }
				defer if err != .None { delete(owned_id, caller) }
				option, ready := make_option(value)
				if !ready { return nil, .Unavailable }
				return Win_Back_Offer{id = owned_id, terms = terms, option = option}, .None
			}
		}
		return nil, .Unavailable
	}

	// Both results borrow their inputs. Keep the ranking supplied by StoreKit.
	@(private)
	ranked_win_back_offer :: proc(ids: []string, values: []api.Product_SubscriptionOffer) -> (offer: api.Product_SubscriptionOffer, id: string, ok: bool) {
		best := len(ids)
		for value in values {
			identifier := api.Product_SubscriptionOffer_id(value) or_return
			defer api.Optional_String_destroy(identifier)
			code, present := identifier.?
			if !present || code == "" { continue }
			for eligible, rank in ids[:best] {
				if code == eligible {
					offer, id, best = value, eligible, rank
					break
				}
			}
			if best == 0 { break }
		}
		return offer, id, true
	}
}
