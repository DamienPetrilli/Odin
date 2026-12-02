#+build darwin arm64
#+vet tabs style semicolon

/*
StoreKit purchases, consumable delivery, subscriptions, entitlements and transaction updates on Apple platforms.

Use `Product_type` to select how to sell a catalog item. It returns an Odin
`Product_Type`. An unfamiliar SDK value yields `.Unknown, true`. A failed
read yields `ok == false`. The same classification is available on a verified
transaction through `Transaction_product_type`.

**Sell a non-consumable**

This example sells a one-time Pro unlock on arm64 iOS 15+ or macOS 12+.
Create a local StoreKit Configuration file in Xcode. Add a Non-Consumable with
the product ID `com.example.editor.pro`, a price and a display name. Select the
file under Edit Scheme → Run → Options → StoreKit Configuration. Run the app
from that scheme to try the purchase with Apple's local payment sheet.

Call `load_store` and `recover_unfinished` when the app opens. Show the
localized catalog price on the Buy button. Enable it when `pro_product != nil`,
payments are allowed, `purchasing` is false and Pro is still locked.
Wire the tap to `buy_pro`. Call these procedures on the main executor. A false
return from `load_store` or `buy_pro` means the requested catalog or purchase
operation did not start.

Example:
	import "core:fmt"
	import sk "vendor:darwin/StoreKit"

	PRO_ID :: "com.example.editor.pro"
	pro_product: sk.Product
	updates, unfinished: sk.Transaction_Listener
	pro_enabled, purchasing: bool

	load_store :: proc() -> bool {
		if !sk.is_listening(&updates) && !sk.listen(&updates, .Updates, transaction_received, listener_closed) {
			return false
		}
		task := sk.products({PRO_ID}, catalog_received) or_return
		sk.task_release(task)
		return true
	}

	catalog_received :: proc(_: sk.Task, items: []sk.Product, err: sk.Error) {
		defer sk.Error_destroy(err)
		defer sk.products_destroy(items)
		if err != nil || len(items) != 1 {
			fmt.println("Pro is unavailable")
			return
		}
		price, ok := sk.Product_display_price(items[0])
		if !ok { return }
		defer delete(price)
		fmt.println("Buy Pro for", price) // Set the button title here.
		sk.Product_destroy(pro_product)
		pro_product = items[0]
		items[0] = nil // The app now owns this product until shutdown.
	}

	buy_pro :: proc() -> bool {
		if pro_product == nil || pro_enabled || purchasing || !sk.can_make_payments() {
			return false
		}
		task := sk.purchase(pro_product, purchase_received) or_return
		purchasing = true
		sk.task_release(task)
		return true
	}

	purchase_received :: proc(_: sk.Task, result: sk.Purchase_Result, err: sk.Error) {
		defer sk.Purchase_Result_destroy(result)
		defer sk.Error_destroy(err)
		purchasing = false
		if err != nil {
			fmt.println("Purchase failed")
			return
		}
		switch outcome in result {
		case sk.Purchase_Success:
			deliver_pro(outcome.value)
		case sk.Purchase_Pending:
			fmt.println("Awaiting approval") // A later approval arrives through .Updates.
		case sk.Purchase_Cancelled:
			return // The buyer dismissed the sheet.
		case sk.Purchase_Unknown:
			fmt.println("Unrecognized purchase outcome")
		}
	}

	transaction_received :: proc(_: ^sk.Transaction_Listener, item: sk.Verification) {
		deliver_pro(item)
	}

	// Call at launch and when the app returns to the foreground.
	recover_unfinished :: proc() -> bool {
		if sk.is_listening(&unfinished) { return true }
		return sk.listen(&unfinished, .Unfinished, transaction_received, listener_closed)
	}

	listener_closed :: proc(listener: ^sk.Transaction_Listener, reason: sk.Listener_End) {
		if reason == .Stopped || reason == .Exhausted && listener.stream == .Unfinished { return }
		fmt.println("Transaction listener closed:", listener.stream, reason)
	}

	deliver_pro :: proc(item: sk.Verification) {
		verified, ok := item.(sk.Verified)
		if !ok { return }
		tx := verified.value // Borrowed from item for this call.
		id, readable := sk.Transaction_product_id(tx)
		if !readable { return }
		defer delete(id)
		if id != PRO_ID { return }
		revoked, got_date := sk.Transaction_revocation_date(tx)
		if !got_date { return }
		pro_enabled = revoked == nil // The app reads this flag to enable its Pro tools.
		task, started := sk.finish(tx, finished)
		if started {
			sk.task_release(task)
		} else {
			fmt.println("Will retry the unfinished transaction")
		}
	}

	finished :: proc(_: sk.Task) {
		fmt.println("Transaction finished")
	}

**Relaunch, pending purchases and refunds**

The example delivers a built-in feature by setting a flag. Setting it twice is safe.
The listener started by `load_store` handles later approvals and revocations.
Restart it after an unexpected close. Call `recover_unfinished` at launch and
on return to the foreground to pick up a delivery or finish interrupted earlier.
An approval can become visible after a scan ends. Keep the updates listener active.
For content
that requires a download or database write, finish only after delivery succeeds.
Key any one-time side effect by `Transaction_id` so a retry cannot deliver twice.
StoreKit Testing on iOS can issue transaction ID zero. Use a separate flag or
optional value when tracking whether a purchase callback has delivered an ID.

Rebuild the Pro flag at launch from `.Entitlements`. Collect verified, unrevoked
matches for `PRO_ID` and publish that snapshot once the stream ends with
`.Exhausted`. A successful empty scan means no current entitlement. Preserve the
previous access decision on a read or conversion failure. Reconcile any updates
received during the scan. A user-initiated Restore Purchases button can call
`restore` and rescan entitlements after it succeeds.

**Sell consumable credits**

Add a Consumable with ID `com.example.editor.credits` to the same Xcode
configuration and load it with `products`. This example sells packs of 100
credits. Re-enable Buy after completion so the customer can repurchase.
Use `packs_received` as the item callback for the `.Updates` and `.Unfinished`
listeners shown above. Consumables do not appear in `.Entitlements`.

```odin
buy_packs :: proc(product: sk.Product, units: int) -> bool {
	kind := sk.Product_type(product) or_return
	if kind != .Consumable { return false }
	option := sk.purchase_quantity(units) or_return
	defer sk.Purchase_Option_destroy(option)
	task := sk.purchase(product, {option}, packs_purchased) or_return
	sk.task_release(task)
	return true
}

packs_purchased :: proc(_: sk.Task, result: sk.Purchase_Result, err: sk.Error) {
	defer sk.Error_destroy(err)
	defer sk.Purchase_Result_destroy(result)
	if err != nil { return }
	if success, ok := result.(sk.Purchase_Success); ok {
		deliver_packs(success.value)
	}
}

packs_received :: proc(_: ^sk.Transaction_Listener, item: sk.Verification) {
	deliver_packs(item)
}

deliver_packs :: proc(item: sk.Verification) {
	verified, ok := item.(sk.Verified)
	if !ok { return }
	tx := verified.value
	kind, typed := sk.Transaction_product_type(tx)
	if !typed || kind != .Consumable { return }
	id, read := sk.Transaction_product_id(tx)
	if !read { return }
	defer delete(id)
	if id != "com.example.editor.credits" { return }
	revoked, checked := sk.Transaction_revocation_date(tx)
	if !checked || revoked != nil { return }
	units := sk.Transaction_purchased_quantity(tx)
	if units < 1 || units > 10 { return }
	if !credit_once(sk.Transaction_id(tx), 100 * units) { return }
	if task, started := sk.finish(tx, finished); started { sk.task_release(task) }
}
```

`credit_once` is an application procedure. For a local SQLite wallet, create
the table below once. Bind the 64-bit transaction ID as eight big-endian bytes
and the credit amount as an integer. Return true after the insert commits,
including when the same ID already exists. On a storage error return false
and leave the transaction unfinished. The `finished` callback above needs
no wallet logic.

```sql
CREATE TABLE grants (tx BLOB PRIMARY KEY NOT NULL, credits INTEGER NOT NULL CHECK (credits > 0));
INSERT INTO grants(tx, credits) VALUES (?1, ?2) ON CONFLICT(tx) DO NOTHING;
SELECT COALESCE(SUM(credits), 0) FROM grants;
```

Each row is a credit grant. Two purchases of the same product have different
transaction IDs and create two rows. A crash after commit and before `finish`
replays the existing ID and adds zero credits. Keep grant IDs after credits
are spent. If the wallet maintains a separate balance, insert the grant and
update that balance in the same database transaction, adding credits only
when the insert creates a row. A wallet shared across devices needs the same
uniqueness rule in its shared store.

**Sell a 30-day non-renewing pass**

Create a Non-Renewing Subscription named `com.example.editor.pass30` in the
Xcode configuration. This pass lasts 30 consecutive 24-hour days starting
at the verified purchase date. The app allows another purchase after expiry.
Each purchase starts its own term. Apple lets the app choose this policy.

```odin
import "core:time"
import sk "vendor:darwin/StoreKit"

PASS_ID :: "com.example.editor.pass30"
PASS_TERM :: 30 * 24 * time.Hour

Pass :: struct {
	id:      u64,
	period:  sk.Non_Renewing_Period,
	revoked: bool,
}

current_pass, snapshot: Pass
scan: sk.Transaction_Listener
scan_failed, entitlements_checked, purchasing: bool

has_pass :: proc() -> bool {
	return !current_pass.revoked && sk.non_renewing_active(current_pass.period)
}

buy_pass :: proc(product: sk.Product) -> bool {
	if !entitlements_checked || sk.is_listening(&scan) || purchasing || has_pass() { return false }
	kind := sk.Product_type(product) or_return
	if kind != .Non_Renewing_Subscription { return false }
	id := sk.Product_id(product) or_return
	defer delete(id)
	if id != PASS_ID { return false }

	task := sk.purchase(product, pass_purchased) or_return
	purchasing = true
	sk.task_release(task)
	return true
}

pass_purchased :: proc(_: sk.Task, result: sk.Purchase_Result, err: sk.Error) {
	defer sk.Error_destroy(err)
	defer sk.Purchase_Result_destroy(result)
	purchasing = false
	if err != nil { return }
	if purchase, ok := result.(sk.Purchase_Success); ok {
		observe_pass(purchase.value, false)
	}
}

// A repeated delivery keeps its original deadline. A refund wins over a
// previous observation of the same transaction.
keep_latest :: proc(dst: ^Pass, p: Pass) {
	if dst.period.starts_at == dst.period.expires_at ||
	   p.period.starts_at > dst.period.starts_at ||
	   p.period.starts_at == dst.period.starts_at && p.id > dst.id ||
	   p.id == dst.id && p.revoked {
		dst^ = p
	}
}

observe_pass :: proc(item: sk.Verification, from_scan: bool) -> bool {
	v := item.(sk.Verified) or_return
	id := sk.Transaction_product_id(v.value) or_return
	defer delete(id)
	if id != PASS_ID { return true }
	period := sk.non_renewing_period(v, PASS_TERM) or_return
	revoked := sk.Transaction_revocation_date(v.value) or_return
	p := Pass{sk.Transaction_id(v.value), period, revoked != nil}
	if from_scan || sk.is_listening(&scan) { keep_latest(&snapshot, p) }
	if !from_scan {
		keep_latest(&current_pass, p)
		if task, started := sk.finish(v.value, pass_finished); started { sk.task_release(task) }
	}
	return true
}

pass_finished :: proc(_: sk.Task) {}

// Call at launch and after restore. The listener borrows each result.
refresh_pass :: proc() -> bool {
	if sk.is_listening(&scan) { return false }
	snapshot = {}
	scan_failed = false
	return sk.listen(&scan, .Entitlements, pass_item, pass_scan_closed)
}

pass_item :: proc(l: ^sk.Transaction_Listener, item: sk.Verification) {
	from_scan := l.stream == .Entitlements
	if !observe_pass(item, from_scan) && from_scan { scan_failed = true }
}

pass_scan_closed :: proc(_: ^sk.Transaction_Listener, reason: sk.Listener_End) {
	if reason == .Exhausted && !scan_failed {
		current_pass = snapshot
		entitlements_checked = true
	}
}
```

Start the long-lived `.Updates` listener and an `.Unfinished` listener with
`pass_item` when the app launches (see the listener example above). Then call
`refresh_pass()`. A successful empty scan clears access. A failed scan leaves
access intact so the app can retry. Live deliveries during a scan update both
the current pass and the snapshot. StoreKit can include a finished, expired
pass in `.Entitlements`.

Check `has_pass()` when opening the feature and when returning to the foreground.
Schedule a UI refresh for `period.expires_at` if the screen remains open. Access
ends at that instant, even if StoreKit sends no update. Replaying the same
signed purchase yields the same deadline. A later verified purchase yields a
new deadline. `non_renewing_active(period, now)` accepts an explicit Swift
reference date for an app with a trusted clock.

**Sell monthly subscriptions with Basic and Plus tiers**

Put Basic and Plus monthly products in one subscription group. In App Store Connect,
rank Plus at level 1 and Basic at level 2. StoreKit
supplies the end of each paid period. Turning off renewal changes the next
charge. Access continues until the current deadline. A successful renewal
has a new transaction ID and a later deadline. The catalog interval describes
the offer. Use the signed status deadlines to decide access.

An upgrade delivers Plus immediately. When the customer schedules a downgrade,
Plus remains active until StoreKit renews to Basic. Call
`refresh_monthly` with the catalog product at launch, on return from Manage
Subscriptions, and when StoreKit sends a transaction update. Refresh again at
the displayed deadline. `has_monthly_access` checks the clock each time the
customer opens the paid feature.

If you already have a transaction ID, `subscription_status(id, completion)`
looks up that one subscription on iOS 18.4 or macOS 15.4 and later. On older
systems it returns `nil, false` and the group refresh below is available.
The completion receives `Maybe(Subscription_Status)` and `Error`. A successful
lookup may be empty. Use `subscription_period` to verify a present status and
`Subscription_Status_destroy` to release it. Release an owned error with
`Error_destroy`. A group refresh can return several statuses for the customer.

```odin
import sk "vendor:darwin/StoreKit"

Tier :: enum { None, Basic, Plus }

Plan :: struct {
	period:    sk.Subscription_Period,
	tier:      Tier,
	renews_to: Tier,
}

tier_for :: proc(id: string) -> Tier {
	switch id {
	case "com.example.basic": return .Basic
	case "com.example.plus":  return .Plus
	}
	return .None
}

monthly: map[u64]Plan // Keyed by the verified original transaction ID.
refreshing, refresh_again: bool
monthly_group: string // Owned by the app for its lifetime.

refresh_monthly :: proc(product: sk.Product) -> bool {
	if monthly_group == "" {
		interval := sk.Product_subscription_period(product) or_return
		if interval.count != 1 || interval.unit != .Month { return false }
		monthly_group = sk.subscription_group_id(product) or_return
	}
	return refresh_group()
}

refresh_group :: proc() -> bool {
	if refreshing {
		refresh_again = true
		return true
	}
	task := sk.subscription_statuses(monthly_group, received_status) or_return
	refreshing = true
	sk.task_release(task)
	return true
}

received_status :: proc(_: sk.Task, items: []sk.Subscription_Status, err: sk.Error) {
	defer sk.Error_destroy(err)
	defer sk.subscription_statuses_destroy(items)
	defer {
		refreshing = false
		if refresh_again {
			refresh_again = false
			refresh_group()
		}
	}
	if err != nil { return } // Keep the last verified deadline and retry.
	update_monthly(items)
}

update_monthly :: proc(items: []sk.Subscription_Status) -> bool {
	if len(items) == 0 {
		delete(monthly)
		monthly = nil
		return true
	}
	now := sk.current_store_date()
	next, alloc_err := make(map[u64]Plan, len(items) + len(monthly))
	if alloc_err != nil { return false }
	published := false
	defer if !published { delete(next) }
	partial := false
	for item in items {
		p, read_err := sk.read_subscription_period(item)
		switch read_err {
		case .None:
		case .Unverified:
			partial = true
			continue
		case .Unavailable: return false
		}
		// Record verified expiry or revocation even during a partial refresh.
		next[p.original_id] = {period = p}
		if !sk.subscription_active(p, now) { continue }
		current, renewal, read := sk.subscription_products(item)
		if !read { return false }
		defer delete(current)
		renews_to := Tier.None
		if preference, present := renewal.?; present {
			renews_to = tier_for(preference)
			delete(preference)
		}
		next[p.original_id] = {p, tier_for(current), renews_to}
	}
	if partial {
		for id, plan in monthly {
			_, refreshed := next[id]
			if !refreshed && sk.subscription_active(plan.period, now) { next[id] = plan }
		}
	}
	delete(monthly)
	monthly = next
	published = true
	return true
}

active_plan :: proc() -> (best: Plan) {
	now := sk.current_store_date()
	for _, plan in monthly {
		if !sk.subscription_active(plan.period, now) || plan.tier == .None { continue }
		end := plan.period.access_until.? or_continue
		best_end := best.period.access_until.? or_else 0
		if plan.tier > best.tier || (plan.tier == best.tier && end > best_end) {
			best = plan
		}
	}
	return
}

has_monthly_access :: proc() -> bool {
	return active_plan().tier != .None
}

monthly_label :: proc() -> string {
	if plan := active_plan(); plan.tier != .None {
		if plan.period.state == .Grace_Period { return "Access continues during billing grace" }
		if plan.period.will_renew && plan.period.price_increase == .Pending {
			return "Price increase pending"
		}
		if plan.tier == .Plus && plan.renews_to == .Basic { return "Plus until renewal, then Basic" }
		return "Renews automatically" if plan.period.will_renew else "Access until period ends"
	}
	for _, plan in monthly {
		if plan.period.in_billing_retry { return "Payment retry in progress" }
	}
	return "Subscribe"
}
```

Start a purchase with `sk.purchase(product, completion)` as in the purchase
example above. Deliver a verified transaction for your product, refresh the
group, and finish the delivered transaction. Also listen for renewals through
`.Updates` and recover outstanding deliveries through `.Unfinished`. A change
to renewal preference alone can be observed by refreshing the group when the
customer returns from subscription management.

To refresh Basic and Plus while your store is open, start a subscription
watch on the main executor. Start it before the initial group read. StoreKit
can report a renewal preference change without a new purchase to deliver.

```odin
subscription_watch: sk.Subscription_Watch

open_monthly_store :: proc(product: sk.Product) -> bool {
	if !sk.watch_subscriptions(&subscription_watch, plan_changed, watch_closed) { return false }
	if refresh_monthly(product) { return true }
	sk.stop_subscription_watch(&subscription_watch)
	return false
}

plan_changed :: proc(_: ^sk.Subscription_Watch, _: sk.Subscription_Status) {
	// Re-read the group so another family member's grant is counted too.
	if !refresh_group() { fmt.println("Could not start a subscription refresh") }
}

watch_closed :: proc(_: ^sk.Subscription_Watch, end: sk.Listener_End) {
	if end != .Stopped { fmt.println("Subscription updates ended", end) }
}
```

Call `stop_subscription_watch(&subscription_watch)` when closing the store.
Keep its storage alive through `watch_closed`. Release `monthly` and the
owned `monthly_group` string after outstanding refresh callbacks have drained.
Keep the transaction listener running for purchases that still need delivery.

`paid_until` is the signed transaction expiry. During billing grace,
`access_until` uses the verified grace deadline. `in_billing_retry` reflects the signed renewal info
and can be true while the subscription still grants access. Keep the paid feature available throughout that
interval, even after the paid expiry. Schedule the next refresh at the grace
deadline. A cached status can still say `.Grace_Period` after that instant.
If the payment recovers, a fresh verified status supplies the new
paid deadline and the same access check opens the feature again.

The signed `price_increase` field distinguishes `.None`, `.Pending` and
`.Agreed`. Keep the current entitlement through its verified access deadline
when a customer declines the increase and automatic renewal turns off.
StoreKit also reports `.Agreed` for increases that take effect after customer
notification without requiring explicit consent.
[[Managing subscription price increases;https://developer.apple.com/documentation/storekit/managing-price-increases-for-auto-renewable-subscriptions]]

Billing retry outside grace,
revocation, a superseded product, expiry, and an unfamiliar state grant no
access. A group may contain multiple statuses through Family Sharing. The example
uses the highest active tier, then its latest deadline. A rejected signature
cannot grant or extend access. Other verified grants still take effect. On a
partial response the app carries forward a previously verified grant only to
its original deadline, unless a verified status has replaced it. A complete
empty response clears the cache. To gate a Plus feature, check
`active_plan().tier == .Plus`. Use the verified transaction's ownership
before asking the viewer to update a payment method for a shared purchase.
[[Testing Family Sharing;https://developer.apple.com/documentation/storekit/testing-family-sharing]]

Pass the selected catalog product to
`sk.purchase` for either change. After the purchase, read the verified group
status again. Only the current product grants its tier. The renewal preference
can name a different product for the next period, or be nil when renewal is off.

**Switch between standard plans at the same service level**

For example, a reader can select another monthly plan or move from monthly
to annual billing. Compare levels only for products in the same group.
`subscription_group_level` reads the rank on iOS 16.4 and macOS 13.3 or
later. Apps targeting iOS 15 or macOS 12 can use the same call. It returns
`ok == false` on older systems or when StoreKit has no rank.

On the same OS versions, read the localized heading once when building
the catalog. Key the plans by `subscription_group_id`. Different groups can
have the same display name, and the same group can have different names in
different languages.

```odin
show_group_heading :: proc(product: sk.Product) -> bool {
	name := sk.subscription_group_display_name(product) or_return
	defer delete(name)
	if name != "" { draw_heading(name) }
	return true
}
```

A subscription without a group localization can return an empty name with a
successful read. A product without subscription information returns `ok == false`.
[[Apple's group display name;https://developer.apple.com/documentation/storekit/product/subscriptioninfo/groupdisplayname]]

```odin
show_plan_change :: proc(status: sk.Subscription_Status) -> bool {
	current, renewal := sk.subscription_products(status) or_return
	defer delete(current)
	show_current_plan(current)
	if next, recorded := renewal.?; recorded {
		defer delete(next)
		if next != current { show_plan_at_renewal(next) }
	}
	return true
}
```

For standard pay-up-front subscriptions at the same level, a switch between
plans of equal duration takes effect immediately. A different duration takes
effect at renewal. Read the verified current product after each change and
apply its signed access deadline. The app supplies the two display procedures.
[[Apple's subscription levels;https://developer.apple.com/help/app-store-connect/reference/in-app-purchases-and-subscriptions/auto-renewable-subscription-information]]

**Manage subscriptions in the customer's iPad or iPhone window**

Pass the scene that owns the tapped Manage button. On iOS 15 or later,
`manage_subscriptions(scene, done)` opens the system sheet. On iOS 17 or later,
pass the group ID to open that subscription group directly. An app targeting
iOS 15 can use both calls. The group overload returns `nil, false` on older
systems. Use the general sheet when you want to offer management there.
The task retains the scene and copies the group ID when the call starts.

```odin
show_manage :: proc(window: ^UI.Window) -> bool {
	scene := UI.Window_windowScene(window)
	if scene == nil || monthly_group == "" { return false }
	task := sk.manage_subscriptions(scene, monthly_group, manage_done) or_return
	sk.task_release(task)
	return true
}

manage_done :: proc(_: sk.Task, err: sk.Error) {
	defer sk.Error_destroy(err)
	if err != nil { fmt.println("Could not present subscription management", err) }
	if !refresh_group() { fmt.println("Could not start a subscription refresh") }
}
```

This uses `monthly_group` and `refresh_group` from the Basic and Plus example.
On iPad, two windows can have management sheets open at the same time. Get the
scene from each tapped button's window. If dismissal updates that window's UI,
store the returned task in its window state. In the completion, match the task
to the window, clear it and release the owned handle. The other window can
keep its sheet open. The example releases the handle at start because both
windows refresh the same subscription group.

After a customer turns off renewal, `period.will_renew` becomes false while
`sk.subscription_active(period)` stays true through the remaining paid time.
Read the group again at launch to recover the same deadline after a restart.
[[Apple's subscription management sheet;https://developer.apple.com/documentation/storekit/appstore/showmanagesubscriptions(in:)]]

**Redeem an offer code**

On iOS 16 or later, pass the window scene that owns the Redeem button. Apps
targeting iOS 15 get `nil, false` on systems without the sheet.
With a minimum of macOS 15, pass the presenting AppKit
view controller to the same procedure.
Keep the transaction listener running before presenting the sheet.

```odin
show_redeem :: proc(scene: ^UI.WindowScene) -> bool {
	task := sk.present_offer_code_sheet(scene, redeem_done) or_return
	sk.task_release(task)
	return true
}

redeem_done :: proc(_: sk.Task, err: sk.Error) {
	defer sk.Error_destroy(err)
	if err != nil { fmt.println("Could not present offer code sheet", err) }
}
```

The sheet can still be open when the transaction arrives. Grant content when
the listener receives the verified purchase, record delivery once by transaction
ID, then finish it. This also handles a code redeemed outside the app.
Read `Transaction_offer` on that transaction to identify the offer.
[[Apple's offer code redemption guide;https://developer.apple.com/documentation/storekit/supporting-offer-codes-in-your-app]]

**Request a refund in the app**

Use a verified transaction ID and present in the window that owns the Refund
button. On iOS the presenter is a UIKit window scene. On macOS pass the AppKit
view controller displaying the purchase. The Swift importer retains the presenter through
completion. Release the task when the app has no further use for the handle.

```odin
import sk "vendor:darwin/StoreKit"
import UI "vendor:darwin/UIKit"

request_refund :: proc(id: u64, window: ^UI.Window) -> bool {
	task := sk.request_refund(id, UI.Window_windowScene(window), refund_returned) or_return
	sk.task_release(task)
	return true
}

refund_returned :: proc(_: sk.Task, result: sk.Refund_Result, err: sk.Error) {
	defer sk.Refund_Result_destroy(result)
	defer sk.Error_destroy(err)
	if err != nil { return } // Report the request error and preserve access.
	switch _ in result {
	case sk.Refund_Submitted: // Show a submission receipt. Apple decides the refund.
	case sk.Refund_Cancelled: // The customer dismissed the sheet.
	case sk.Refund_Unknown:   // Preserve access for future status values.
	}
}
```

Keep listening to verified transaction updates. Apply the signed revocation
date to the affected transaction and reconcile current entitlements on launch.
`Transaction_revocation_reason` returns an optional integer code with no
cleanup. A revocation can also arise from Family Sharing. A submitted or cancelled
sheet by itself leaves the entitlement intact. Applications that need a decline
notification use App Store Server Notifications V2.

**Presentation and ownership**

On an iPad running iPadOS 18.2 or later, use
`purchase_confirm_in(pro_product, view_controller, purchase_received)` with the
UIKit view controller from the window where the buyer tapped. An app targeting
iOS 15 can use the same call. On older systems it returns `nil, false` and
the completion does not run. Use `purchase` if system-selected presentation
is appropriate there. To attach options, pass a slice before the completion.
On macOS apps targeting 15.2+, pass the AppKit window where the buyer clicked
to tell StoreKit where to present confirmation. The binding retains the window
through the async call, so the app can release its own reference after starting.

```odin
buy_in_window :: proc(product: sk.Product, window: ^AppKit.Window) -> bool {
	task := sk.purchase_confirm_in(product, window, purchase_received) or_return
	sk.task_release(task)
	return true
}
```

Releasing a started task handle leaves the operation running. Use `task_cancel`
to request cancellation. Completion borrows the task. The catalog callback owns
its slice and products. The purchase callback owns its result and error. Each
successful string getter returns a caller-owned Odin string. Release these values
with the allocator used to obtain them. At shutdown call `stop_listening` on both listeners and release the catalog entry
with `Product_destroy(pro_product)`. Keep callback state alive until outstanding calls drain.

A listener starts zero-initialized and its address must stay valid through the
close callback, including after `stop_listening`. The item callback borrows the
verification. Use `Transaction_copy` to keep a transaction past that callback.
An unrecognized thrown error retains its Swift error box. Use `error_description`
on the box for diagnostics.

Signed transactions

Pass the verification received by the listener to `Verification_jws` to get the
original compact signed transaction as an owned Odin string. Release it with
`delete(signed)`. An unverified result can also carry signed text. Grant access
only after successful verification.

Read `price := sk.Product_price(product) or_return` for calculations. The
magnitude is `coefficient * 10^exponent`; `negative` carries the sign. For example,
2.99 has coefficient 299 and exponent -2, and 0.125 has coefficient 125 and
exponent -3. The value is allocation-free. Use `Product_display_price` for
localized price text. For calculations across products, read the storefront
currency with the amount and compare currency codes before adding prices.

	amount, currency := sk.price_and_currency(product) or_return
	defer delete(currency)

The amount is an exact decimal value. The caller owns the currency string.
On iOS 15 and macOS 12, StoreKit can return an empty code if it cannot
determine the price locale. Check for an empty string before doing currency
arithmetic. A failed conversion returns `ok = false`.

Use `Transaction_json_representation` to read the transaction JSON as an owned
`[]u8`. The header, payload, signature and signed bytes are available from the
verification. Each call creates an independent slice. Release it with
`delete(bytes)`. Forward the original JWS for signature verification.

Transaction history and shared benefits

Use a finite scan to show a purchase history or refresh entitlements for one
product. Pass an empty ID to read every product. The package uses StoreKit’s
scoped query when available and filters the sequence locally on older systems.

```odin
// scan lives in application state through closed. Each item is borrowed.
started := sk.scan_transactions(&scan, .Entitlements, "reader.unlock", received, closed)

received :: proc(_: ^sk.Transaction_Scan, item: sk.Verification) {
	if verified, ok := item.(sk.Verified); ok {
		// Record a candidate grant in the pending snapshot.
		record_candidate(sk.Transaction_id(verified.value))
	} else {
		mark_snapshot_incomplete()
	}
}

closed :: proc(_: ^sk.Transaction_Scan, end: sk.Listener_End) {
	if end == .Exhausted && snapshot_complete() { publish_snapshot() }
}
```

When two product IDs unlock one benefit, collect both entitlement snapshots
before publishing. Keep the benefit active while either product grants access.
A refund remains visible in history. A failed or stopped refresh leaves the
last complete entitlement snapshot in effect.

`Product_is_family_shareable(product)` reads the catalog setting.
`Transaction_ownership(tx)` reads the signed ownership code. The caller owns
the string and can compare it with `OWNERSHIP_PURCHASED` or
`OWNERSHIP_FAMILY_SHARED`. Release it with `delete(string(ownership))`.

Storefront changes

Start a watch on the main executor when opening the store. Fetch the initial
catalog after starting the watch. Refetch the product IDs and their prices on
each change. Use the product’s price currency for calculations.

```odin
// Keep watch in application state until closed runs.
started := sk.watch_storefront(&watch, store_changed, closed)
if started { refresh_catalog() }

latest_catalog: sk.Task

refresh_catalog :: proc() {
	sk.Product_destroy(pro_product)
	pro_product = nil
	disable_buy_button()
	task, started := sk.products({PRO_ID}, catalog_ready)
	latest_catalog = task
	if !started { show_catalog_unavailable() }
}

catalog_ready :: proc(task: sk.Task, items: []sk.Product, err: sk.Error) {
	defer sk.task_release(task)
	defer sk.products_destroy(items)
	defer sk.Error_destroy(err)
	if task != latest_catalog { return }
	latest_catalog = nil
	if err != nil || len(items) != 1 { show_catalog_unavailable(); return }
	price, ok := sk.Product_display_price(items[0])
	if !ok { show_catalog_unavailable(); return }
	defer delete(price)
	pro_product = items[0]
	items[0] = nil
	show_buy_button(price)
}

store_changed :: proc(_: ^sk.Storefront_Watch, store: sk.Storefront) {
	refresh_catalog()
	id, country, ok := sk.storefront_details(store)
	if !ok { return }
	defer delete(id)
	defer delete(country)
	show_store_region(id, country)
}

closed :: proc(_: ^sk.Storefront_Watch, reason: sk.Listener_End) {
	if reason != .Stopped { report_store_watch_end(reason) }
}
```

The change callback borrows `store`. Use `Storefront_copy` if it must outlive
the callback. `stop_storefront_watch(&watch)` also works inside the callback.
On closing the store, clear `latest_catalog` to discard outstanding catalog
responses, and stop the watch. To read the current region once, call
`current_storefront`. Its callback receives `Maybe(Storefront)` and a
conversion flag. Destroy a present storefront when finished.

[[Setting up StoreKit Testing in Xcode;https://developer.apple.com/documentation/xcode/setting-up-storekit-testing-in-xcode]]

**Purchase cookbook**

Choose the example above by what the customer keeps after paying. Each uses one
package import, `import sk "vendor:darwin/StoreKit"`.

- **Unlock Pro once.** Start with `buy_pro` and `deliver_pro`. Enable the
  feature after a verified purchase. On the next launch rebuild access from
  `.Entitlements`. If several products grant Pro, keep access while any grant
  is valid.
- **Sell 100 credits per pack.** Use `buy_packs(product, 3)` for three packs.
  In `deliver_packs`, credit the *signed* quantity. Commit one ledger row per
  transaction ID before finishing. Buying again creates a new row. Replaying
  the same transaction finds the existing row and can safely retry `finish`.
  Restore the balance from the app's ledger. StoreKit excludes consumables
  from current entitlements.
- **Sell a 30-day pass.** Use `buy_pass`, `refresh_pass` and `has_pass`.
  Derive the deadline from the signed purchase date. Compare the clock with
  that deadline when the feature opens. A finished non-renewing pass can
  still appear in current entitlements after its app-defined term ends.
- **Sell Basic and Plus monthly.** Use `refresh_monthly` and `active_tier`.
  The signed transaction identifies the current tier. The renewal preference
  identifies the next one. An upgrade can replace the current transaction
  immediately. A scheduled downgrade keeps the current tier through its paid
  term. Turning off renewal leaves access in place until the deadline.
  In billing grace, use `access_until`. Outside grace, billing retry alone
  grants no access. Use `watch_subscriptions` to refresh the group when
  StoreKit reports changes, including payment recovery.

**Receive a promoted purchase at launch**

Call `watch_purchase_intents` on the main executor as the app starts. This
sequence is available from iOS 16.4 and macOS 14.4. StoreKit delivers the
customer's choice to the callback. Use your regular purchase completion to
verify, deliver and finish the transaction. This example promotes one unlock.
A second intent for it can arrive before the first purchase completes.

```odin
intents: sk.Purchase_Intent_Watch
unlock_purchase_active: bool

start_intents :: proc() -> bool {
	return sk.watch_purchase_intents(&intents, promoted, intents_closed)
}

promoted :: proc(_: ^sk.Purchase_Intent_Watch, intent: sk.Purchase_Intent) {
	if unlock_purchase_active || has_unlock() { return }
	unlock_purchase_active = true
	if !buy_promoted(intent) {
		unlock_purchase_active = false
		show_purchase_unavailable()
	}
}

buy_promoted :: proc(intent: sk.Purchase_Intent) -> bool {
	product := sk.Purchase_Intent_product(intent) or_return
	defer sk.Product_destroy(product)
	option := sk.purchase_intent_option(intent) or_return
	if value, offered := option.?; offered {
		defer sk.Purchase_Option_destroy(value)
		task := sk.purchase(product, {value}, promoted_purchased) or_return
		sk.task_release(task)
		return true
	}
	task := sk.purchase(product, promoted_purchased) or_return
	sk.task_release(task)
	return true
}

promoted_purchased :: proc(task: sk.Task, result: sk.Purchase_Result, err: sk.Error) {
	defer { unlock_purchase_active = false }
	purchased(task, result, err)
}

intents_closed :: proc(_: ^sk.Purchase_Intent_Watch, _: sk.Listener_End) {}
```

The app's `has_unlock` reads its current entitlement. Its ordinary `purchased`
callback owns the result and error and records verified delivery by transaction ID
before finishing. On iPad a second intent can bring the app forward and interrupt
the system confirmation sheet. Let the original completion clear the active flag.
After a cancellation or purchase error, wait for the customer to retry.
`show_purchase_unavailable` handles a failed start. On iOS 18 and
macOS 15 or later, a win-back intent carries an offer. The example passes it
into the purchase. An unreadable or unfamiliar offer stops the purchase.
If login must finish first, keep an explicit `Purchase_Intent_copy` and
destroy it after use. During teardown call `stop_purchase_intent_watch` and
keep the watch alive until `intents_closed` runs.
If the app promotes several products or offers, queue distinct intents while
a sheet is open. Copy each queued intent and destroy it after use.
[[Apple's promoted purchases;https://developer.apple.com/documentation/storekit/supporting-promoted-in-app-purchases-in-your-app]]

**Honor the price on a win-back button**

A subscription can have eligible win-back offers even when the incoming intent
has no offer. If your button promises the offer attached to the intent, require
that option before starting the purchase. An empty option leaves the customer
on the paywall so you can explain that the offer is unavailable.

```odin
buy_win_back_intent :: proc(intent: sk.Purchase_Intent) -> bool {
	option := sk.purchase_intent_option(intent) or_return
	win_back := option.? or_return
	defer sk.Purchase_Option_destroy(win_back)

	product := sk.Purchase_Intent_product(intent) or_return
	defer sk.Product_destroy(product)
	task := sk.purchase(product, {win_back}, purchased) or_return
	sk.task_release(task)
	return true
}
```

In App Store Connect, Streamlined Purchasing controls how an external win-back
redemption reaches the app. With it enabled, reconcile the verified transaction
through your transaction listener. With it disabled, handle the incoming intent
and pass its offer into the purchase. When reporting which discount a customer
received, read `Transaction_offer` and the price on the verified transaction.
[[Apple's win-back purchase flows;https://developer.apple.com/documentation/storekit/supporting-win-back-offers-in-your-app]]

**Buy a subscription with a signed promotional offer**

Read the product's offer catalog when populating your paywall. Each row owns
its identifier and localized price. The list can outlive the product. Store
the list until the customer selects an offer, or copy the selected identifier
if it must outlive the list.

```odin
show_promotions :: proc(product: sk.Product) -> bool {
	offers := sk.Product_promotional_offers(product) or_return
	defer sk.promotional_offers_destroy(offers)
	for offer in offers {
		draw_offer(offer.id, offer.display_price, offer.mode, offer.period, offer.period_count)
	}
	return true
}
```

Ask your server to check the customer's eligibility and sign the selected offer.
Pass the offer identifier and compact JWS through unchanged. StoreKit supplies
the complete set of purchase options. The purchase call copies them before it
returns, so the caller can release the slice immediately after starting the call.
Option construction returns `false` when the selected Swift SDK lacks the
compact JWS constructor.

```odin
buy_promotional_offer :: proc(product: sk.Product, offer_id, compact_jws: string) -> bool {
	options := sk.promotional_offer_options(offer_id, compact_jws) or_return
	defer sk.purchase_options_destroy(options)
	task := sk.purchase(product, options, purchased) or_return
	sk.task_release(task)
	return true
}
```

Use the verified transaction in `purchased` to deliver the subscription.
Before displaying a discount as redeemed, read `Transaction_offer` and match
both `.Promotional` and the offer identifier. A regular purchase can also
produce a verified transaction.
If the signature expires, request a fresh signature before retrying the offer.
[[Apple's promotional offer purchase options;https://developer.apple.com/documentation/storekit/product/purchaseoption/promotionaloffer(_:compactjws:)]]

**Offer a former subscriber a win-back price**

Read a subscription status for the customer's group. StoreKit ranks the
eligible IDs in the signed renewal information. The helper matches them with
the product's catalog and checks the signed transaction's group. An empty
match means there is no eligible offer to display for this product and status.
The read requires iOS 18 or macOS 15.

```odin
show_win_back :: proc(product: sk.Product, status: sk.Subscription_Status) -> sk.Subscription_Read_Error {
	item := sk.preferred_win_back_offer(product, status) or_return
	if offer, present := item.?; present {
		owned_product, ok := sk.Product_copy(product)
		if !ok {
			sk.win_back_offer_destroy(offer)
			return .Unavailable
		}
		// The paywall owns both values until purchase starts or the button is dismissed.
		show_win_back_button(owned_product, offer)
	}
	return .None
}

buy_win_back :: proc(product: sk.Product, offer: sk.Win_Back_Offer) -> bool {
	task := sk.purchase(product, {offer.option}, purchased) or_return
	sk.task_release(task)
	return true
}
```

Display `offer.display_price`, `offer.mode`, `offer.period` and
`offer.period_count` from the same offer used for the button. Call
`win_back_offer_destroy` once when releasing the owned offer. Use the
verified purchase result and the signed offer ID when recording redemption.
[[Apple's win-back merchandising guide;https://developer.apple.com/documentation/storekit/merchandising-win-back-offers-in-your-app]]

**Buy credit packs for a signed-in account**

Pass the stable UUID your app assigned to the account. Release the two options
after starting the purchase. Use the same delivery procedure for the purchase
completion, transaction updates and unfinished transactions.

```odin
import "core:encoding/uuid"

ACCOUNT_PACK_ID :: "com.example.editor.credits"

buy_account_packs :: proc(product: sk.Product, account: uuid.Identifier, units: int) -> bool {
	if !sk.can_make_payments() { return false }
	id := sk.Product_id(product) or_return
	defer delete(id)
	if id != ACCOUNT_PACK_ID { return false }
	quantity := sk.purchase_quantity(units) or_return
	defer sk.Purchase_Option_destroy(quantity)
	token := sk.app_account_token(account) or_return
	defer sk.Purchase_Option_destroy(token)
	task := sk.purchase(product, {quantity, token}, account_packs_purchased) or_return
	sk.task_release(task)
	return true
}

account_packs_purchased :: proc(_: sk.Task, result: sk.Purchase_Result, err: sk.Error) {
	defer sk.Error_destroy(err)
	defer sk.Purchase_Result_destroy(result)
	if err != nil { return }
	if success, ok := result.(sk.Purchase_Success); ok { deliver_account_packs(success.value) }
}

deliver_account_packs :: proc(item: sk.Verification) {
	verified, ok := item.(sk.Verified)
	if !ok { return }
	tx := verified.value
	id, read := sk.Transaction_product_id(tx)
	if !read { return }
	defer delete(id)
	if id != ACCOUNT_PACK_ID { return }
	revoked, checked := sk.Transaction_revocation_date(tx)
	if !checked || revoked != nil { return }
	token, converted := sk.Transaction_app_account_token(tx)
	if !converted { return }
	account, linked := token.?
	if !linked { return }
	units := sk.Transaction_purchased_quantity(tx)
	if units < 1 || units > 10 { return }
	if !credit_account_once(account, sk.Transaction_id(tx), 100 * units) { return }
	if task, started := sk.finish(tx, finished); started { sk.task_release(task) }
}
```

`credit_account_once` is your storage operation. It succeeds when this grant
is committed or the same transaction is already credited to that account.
Use the signed token even if a different customer is now signed in. Define a
claim policy for older purchases with no token. A failed commit leaves the
transaction available for retry.

**Wire a Restore Purchases button**

The 30-day pass can call `refresh_pass` directly at launch. Give the customer
a separate Restore Purchases button for a missing purchase. StoreKit may ask
them to authenticate when the button calls `restore`.

```odin
restore_pass_from_button :: proc() -> bool {
	task := sk.restore(pass_restored) or_return
	sk.task_release(task)
	return true
}

pass_restored :: proc(_: sk.Task, err: sk.Error) {
	defer sk.Error_destroy(err)
	if err != nil {
		fmt.println("Restore failed. Try again.")
		return
	}
	if !refresh_pass() { fmt.println("Refresh access again when the current scan ends.") }
}
```

Disable the button while restoring or scanning. Keep the last verified grant
on failure. Publish the new state when the scan completes. For monthly plans,
use the same button with a completion that refreshes the subscription group:

```odin
monthly_restored :: proc(_: sk.Task, err: sk.Error) {
	defer sk.Error_destroy(err)
	if err != nil {
		fmt.println("Restore failed. Try again.")
		return
	}
	if !refresh_group() { fmt.println("Could not start a subscription refresh") }
}
```

A successful restore means StoreKit finished synchronizing. The verified group
status determines access. For example, someone who turned off renewal yesterday
can still use Plus today if the paid period ends tomorrow. Show the renewal
setting in the billing UI. Gate the feature with `subscription_active`.

**Show a free trial on a monthly plan**

Read the product's offer and check the
customer's eligibility for its group. A group can be eligible even when this
product has no offer. The example keeps one product selected. Call
`check_trial` again when the selection changes, and clear `trial_query` when
the store closes so a late answer cannot update the old button.

```odin
trial_query: sk.Task
trial_period: sk.Billing_Interval

check_trial :: proc(product: sk.Product) -> bool {
	trial_query = nil
	show_regular_price() // App UI, including while eligibility is pending.
	terms := sk.Product_introductory_offer(product) or_return
	offer, present := terms.?
	if !present { return true }
	defer delete(offer.display_price)
	if offer.mode != .Free_Trial || offer.period.unit == .Unknown { return true }
	trial_period = offer.period
	group := sk.subscription_group_id(product) or_return
	defer delete(group)
	trial_query = sk.eligible_for_intro_offer(group, trial_checked) or_return
	return true
}

trial_checked :: proc(task: sk.Task, eligible: bool) {
	defer sk.task_release(task)
	if task != trial_query { return }
	trial_query = nil
	if eligible { show_free_trial(trial_period.count, trial_period.unit) }
}
```

For a paid introduction, show `offer.display_price` and its calendar
`period`. With `.Pay_As_You_Go`, that price applies to each of
`period_count` periods. With `.Pay_Up_Front`, it covers the full offer
period in one payment. Show the regular price and renewal interval alongside
the introduction. For example, Apple's Food Truck monthly plan shows $2.49
per month for three months, then $4.99 per month in its US test store. Use
StoreKit's localized prices in the actual storefront. Keep the regular button
when the mode is unknown. Use the ordinary purchase procedure for the selected
product. [[Food Truck's StoreKit configuration;https://github.com/apple/sample-food-truck/blob/main/App/Store/Products.storekit]]
[[Apple's group eligibility rules;https://developer.apple.com/documentation/storekit/product/subscriptioninfo/iseligibleforintrooffer(for:)]]

**Look up a purchase by product ID**

Use `latest_transaction` for one product on a purchase history screen. A
successful lookup can return no record. A matching record can be revoked or
expired. Use `.Entitlements` to decide what the customer can use today.

```odin
load_last_purchase :: proc(product_id: string) -> bool {
	task := sk.latest_transaction(product_id, last_purchase_received) or_return
	sk.task_release(task)
	return true
}

last_purchase_received :: proc(_: sk.Task, item: Maybe(sk.Verification), converted: bool) {
	if !converted { show_history_read_error(); return }
	receipt, found := item.?
	if !found { show_no_history_record(); return }
	defer sk.Verification_destroy(receipt)
	switch value in receipt {
	case sk.Verified:   show_purchase_id(sk.Transaction_id(value.value))
	case sk.Unverified: show_unverified_purchase()
	case:               show_unknown_receipt()
	}
}
```

By default StoreKit omits finished consumables from this lookup unless they
were refunded or revoked. Apps can opt into finished consumable history with
`SKIncludeConsumableInAppPurchaseHistory` on systems that support that key.
[[Apple's latest transaction lookup;https://developer.apple.com/documentation/storekit/transaction/latest(for:)]]

**Test Ask to Buy**

Pass the sandbox option to the same purchase procedure the Buy button uses.
The completion can receive `Purchase_Pending`. An approval may arrive on
`.Updates` while the app runs or in `.Unfinished` after relaunch. Grant and
finish the verified transaction once. A declined request leaves access unchanged.

```odin
request_test_purchase :: proc(product: sk.Product) -> bool {
	option := sk.simulate_ask_to_buy_in_sandbox(true) or_return
	defer sk.Purchase_Option_destroy(option)
	task := sk.purchase(product, {option}, purchase_received) or_return
	sk.task_release(task)
	return true
}
```

In a local Xcode test, enable Ask to Buy in the StoreKit configuration or set
`SKTestSession.askToBuyEnabled`. Use the transaction manager or test session
to approve or decline while the app is closed, then launch it again.
[[Testing Ask to Buy in Xcode;https://developer.apple.com/documentation/storekit/testing-ask-to-buy-in-xcode]]

**Other cases a store needs to handle**

- **Catalog and pricing.** Match returned `Product_id` values to requested
  SKUs. Leave missing products unavailable. Use `Product_display_name`,
  `Product_description` and `Product_display_price` for merchandising.
  Use `price_and_currency` for exact amounts. Refresh the catalog after
  `watch_storefront` reports a change. `current_storefront` reads it once.
- **Presenting payment.** A Buy button can live in Metal, UIKit or AppKit.
  Call `purchase` to present Apple's confirmation. For an explicit presenter
  use `purchase_confirm_in` with the originating UIKit controller on iOS
  18.2+ or AppKit window on macOS 15.2+.
- **Pending, cancelled, or failed.** `Purchase_Pending` leaves delivery
  waiting for a verified event on `.Updates`. For example, a parent can approve
  an Ask to Buy request after the child closes the app. Start the listener
  again at launch and recover unfinished deliveries. `Purchase_Cancelled` returns
  the UI to idle. A failed start schedules no callback. A thrown error arrives
  in the completion's `err`. Keep access unchanged on unverified results,
  conversion failures and unknown outcomes.
- **Recovery and history.** Listen to `.Updates` while running. Drain
  `.Unfinished` after interruption. Use `scan_transactions` with
  `.Entitlements` for current grants or `.History` for past purchases.
  A product ID narrows the scan. Stop a scan with `stop_scan` and drain its
  close callback before reusing its storage.
- **Refunds, revocation and Family Sharing.** Use `request_refund` from the
  customer's purchase history. The sheet can be submitted, cancelled, or
  return an error such as a duplicate request. Change access when verified
  transaction data shows revocation. `Product_is_family_shareable` describes
  the product. `Transaction_ownership` identifies a particular shared grant.
- **Sending evidence to a server.** Forward the original `Verification_jws`
  when the server verifies a purchase. `Transaction_json_representation` and
  the verification byte getters return owned slices. Preserve their lengths
  and release them after use. For diagnosis, `unverified_details` exposes the
  transaction and reason carried by an unverified result.

**Follow along with Apple's examples**

In [[Meet StoreKit 2;https://developer.apple.com/videos/play/wwdc2021/10114/]],
Apple builds a shop for fuel, cars and navigation plans. For fuel, follow
`deliver_packs` to credit a balance once per transaction. For a car, follow
`deliver_pro` to unlock a permanent feature. For the tiered navigation plans,
follow `refresh_monthly` to determine which features the customer can use today.

Apple's [[store sample;https://developer.apple.com/documentation/storekit/implementing-a-store-in-your-app-using-the-storekit-api]]
shows a catalog backed by signed purchases and a persisted consumable balance.
Apple lists iOS 27 and Xcode 27 for that sample project. The Odin package starts
at iOS 15 and macOS 12. The presentation overloads above have their own minimums.
Compare the Odin callbacks above with Apple's
[[purchase result;https://developer.apple.com/documentation/storekit/product/purchaseresult]],
[[current entitlements;https://developer.apple.com/documentation/storekit/transaction/currententitlements]]
and [[customer-initiated restore;https://developer.apple.com/documentation/storekit/appstore/sync()]].

**Forward a signed subscription renewal**

A subscription status contains two signed records. Its transaction describes
the purchase. Its renewal information describes what StoreKit expects for the
next billing period. In a subscription watch callback, read the renewal record
when the server needs it. The app supplies the queue and retry procedures.
`enqueue_renewal` copies the text before returning.

```odin
renewal_changed :: proc(_: ^sk.Subscription_Watch, status: sk.Subscription_Status) {
	signed, err := sk.verified_renewal_jws(status)
	switch err {
	case .None:
		defer delete(signed)
		if !enqueue_renewal(signed) { schedule_renewal_retry() }
	case .Unverified:
		return // Keep the last verified record.
	case .Unavailable:
		schedule_renewal_retry()
	}
}
```

The server verifies the original compact string with
`verifyAndDecodeRenewalInfo`. An updated renewal preference can arrive before
the customer pays for a new period. Use the verified transaction and access
deadline to grant service. To inspect the signature locally, obtain
`Subscription_Status_renewal_info(status)`, defer `Renewal_Verification_destroy`,
and read the header, payload, signed bytes or signature individually.
[[Apple's signed renewal format;https://developer.apple.com/documentation/appstoreserverapi/jwsrenewalinfo]]

**Explain a renewal or an expiration**

Read `Transaction_reason(tx)` on a verified transaction to distinguish a
customer purchase (`.Purchase`) from an automatic charge (`.Renewal`).
For an unfamiliar reason, `Transaction_reason_code(tx)` returns the original
string. The caller owns that string. Before iOS 17 and macOS 14, Apple's
back-deployed getter supplies `"PURCHASE"` when the receipt omits the field.
Use verified transaction JSON when auditing whether the field was present.

StoreKit records why a subscription expired on its verified renewal information.
An active subscription can have auto-renew disabled and still have time left.
Use the paid period and grace deadline to decide access. Read the expiration
reason when explaining an expired subscription to the customer.

```odin
needs_payment_help :: proc(info: sk.Renewal_Info) -> (show: bool, ok: bool) {
	reason := sk.Renewal_Info_expiration_reason(info) or_return
	code, present := reason.?
	return present && code == sk.EXPIRATION_BILLING_ERROR, true
}
```

A successful read with an empty optional means StoreKit supplied no reason.
`EXPIRATION_UNKNOWN` is a signed value. Future numeric values are preserved.
[[Apple's expiration codes;https://developer.apple.com/documentation/appstoreserverapi/expirationintent]]
[[Apple's transaction reasons;https://developer.apple.com/documentation/appstoreserverapi/transactionreason]]

**Recover a signed purchase for your server**

A customer buys three months at an introductory price and then renews at the
regular price. Each charge has its own transaction ID. Reading today's catalog
price would give every row in their purchase history the same amount. Read the
verified transactions for that product instead. The following example queues
the original signed purchases for a server, including after an app relaunch.

```odin
receipt_scan: sk.Transaction_Scan
retry_receipts: bool

recover_receipts :: proc(product_id: string) -> bool {
	// Start one scan at a time. Keep its storage alive until receipts_closed.
	return sk.scan_transactions(&receipt_scan, .History, product_id, queue_receipt, receipts_closed)
}

queue_receipt :: proc(_: ^sk.Transaction_Scan, item: sk.Verification) {
	if verified, ok := item.(sk.Verified); ok {
		signed, copied := sk.Verification_jws(item)
		defer delete(signed)
		if !copied || !store_pending_receipt(sk.Transaction_id(verified.value), signed) {
			retry_receipts = true
		}
	}
}

receipts_closed :: proc(_: ^sk.Transaction_Scan, end: sk.Listener_End) {
	if end != .Exhausted { retry_receipts = true }
}
```

This queue accepts verified transactions. Copying the signed text into an
Odin string can fail if the allocator runs out of memory. Either a failed
copy or a failed write leaves the scan marked for retry. The app supplies
`store_pending_receipt` and copies the text before returning. Make repeated writes of the same
signed record harmless. A later signed revision for the same transaction can
report a refund or revocation, so retain that revision for delivery too.
Clear `retry_receipts` before each retry and retry a failed start as well.
The server verifies the JWS before using its claims. Finishing a purchase
belongs to the delivery path. Browsing history does not deliver anything.
[[Apple's signed transaction format;https://developer.apple.com/documentation/storekit/verificationresult/jwsrepresentation-21vgo]]

A history scan ends after returning the transactions available when it began.
Keep the updates listener running to receive new purchases during the scan.
By default Apple omits ordinary finished consumables from history. Persist the
credit grant and its receipt before finishing the purchase, even if the app
also offers a history screen. [[Apple's transaction history rules;https://developer.apple.com/documentation/storekit/transaction/all]]

For an on-device receipt detail view, read the amount and currency from the
verified transaction. A present zero can mean a free trial. Either field can
be missing. The following procedure leaves an incomplete price undisplayed.

```odin
show_receipt_price :: proc(tx: sk.Transaction) -> bool {
	amount, currency := sk.Transaction_price_and_currency(tx) or_return
	code, has_currency := currency.?
	if !has_currency { return true }
	defer delete(code)
	price, has_price := amount.?
	if has_price { display_charge(price, code) }
	return true
}
```

The exact decimal is in currency units. For comparison, the same $0.99
purchase has a `price` of 990 in the signed JSON, which uses milliunits.
For a quantity purchase, the signed amount already includes all the packs.
If a customer buys three $0.99 packs, show $2.97 on the receipt. Use the
signed quantity to credit three packs in the ledger.
Use the signed currency even if the customer's storefront has since changed.
[[Apple's transaction price;https://developer.apple.com/documentation/storekit/transaction/price]]

To label a receipt, read the offer on the verified transaction. A free trial
and its first full-price renewal share a product ID. Only the trial receipt
has the introductory offer. A code redemption can also carry an identifier.

```odin
show_applied_offer :: proc(tx: sk.Transaction) -> bool {
	item := sk.Transaction_offer(tx) or_return
	offer, present := item.?
	if !present { return true }
	id, has_id := offer.id.?
	if has_id {
		defer delete(id)
		show_offer_identifier(id)
	}
	if mode, provided := offer.mode.?; provided && mode == .Free_Trial {
		duration := sk.Transaction_offer_period(tx) or_return
		if interval, recorded := duration.?; recorded {
			show_trial_length(interval.count, interval.unit)
		}
	}
	return true
}
```

The app supplies the two display procedures. The duration is the calendar interval
recorded on this receipt. It can be absent. A month stays a calendar month.
Earlier deployment targets read the signed ISO 8601 field. A period that cannot
be represented as one positive day, week, month or year count fails conversion.
The code identifier is borrowed during display. A missing mode leaves
`offer.mode` empty. An unfamiliar mode
yields a present `.Unknown`. Use the signed price to show the actual charge.
[[Apple's transaction offer;https://developer.apple.com/documentation/storekit/transaction/offer-swift.property]]

**Handle a failed purchase in the store UI**

Suppose the customer taps Buy on a product that has just been removed from
the storefront. The purchase completion receives an error. Reloading the
catalog gives the customer a useful next action. An invalid quantity calls
for a different response. This example classifies the borrowed error while
the purchase completion still owns it.

```odin
Purchase_Action :: enum {
	Reload_Catalog, Choose_Quantity, Explain_Restriction,
	Show_Regular_Price, Check_Offer, Report_Failure,
}

purchase_action :: proc(err: sk.Error) -> Purchase_Action {
	if cause, known := err.(sk.Purchase_Error); known {
		switch _ in cause {
		case sk.Purchase_Error_Product_Unavailable:  return .Reload_Catalog
		case sk.Purchase_Error_Invalid_Quantity:     return .Choose_Quantity
		case sk.Purchase_Error_Purchase_Not_Allowed: return .Explain_Restriction
		case sk.Purchase_Error_Ineligible_For_Offer: return .Show_Regular_Price
		case sk.Purchase_Error_Invalid_Offer_Identifier, sk.Purchase_Error_Invalid_Offer_Price,
		     sk.Purchase_Error_Invalid_Offer_Signature, sk.Purchase_Error_Missing_Offer_Parameters:
			return .Check_Offer
		case sk.Purchase_Error_Unknown: return .Report_Failure
		}
	}
	return .Report_Failure
}
```

Call `purchase_action(err)` in the `err != nil` branch of `purchase_received`.
Keep the current entitlement and let the customer initiate any new payment.
For an ineligible offer, offer the regular purchase after showing its terms.
An invalid offer identifier, price, signature or missing parameter needs a
configuration or signing fix before retry. Preserve unknown errors for
diagnostics. A result conversion failure can occur after the payment began.
Drain unfinished transactions before inviting another purchase, especially
for consumables. A pending or cancelled outcome with a nil error goes through
the purchase-result switch in `purchase_received`.
[[Apple's purchase errors;https://developer.apple.com/documentation/storekit/product/purchaseerror]]

**Recognizing an earlier purchase of the app**

On iOS 16 or macOS 13 and later, read the signed app transaction to recognize
customers who bought a paid version before the app changed its business model.
This example checks the bundle and the production environment before recording
eligibility. The app supplies its own cutoff and keeps its previous decision
if reading or verification fails.

```odin
import sk "vendor:darwin/StoreKit"
import swift "core:sys/darwin/Swift"

// Seconds since 1 January 2001 UTC. Set this to the actual transition date.
paid_app_cutoff: swift.Date
paid_app_customer: bool

check_app_purchase :: proc() -> bool {
	task := sk.app_transaction(app_received) or_return
	sk.task_release(task)
	return true
}

app_received :: proc(_: sk.Task, item: sk.App_Verification, err: sk.Error) {
	defer sk.Error_destroy(err)
	defer sk.App_Verification_destroy(item)
	if err != nil { return }
	verified, ok := item.(sk.Verified_App)
	if !ok { return }
	tx := verified.value
	bundle, read := sk.App_Transaction_bundle_id(tx)
	if !read { return }
	defer delete(bundle)
	env, read_env := sk.App_Transaction_environment(tx)
	if !read_env { return }
	defer delete(env)
	if bundle != "com.example.reader" || env != "Production" { return }
	bought, dated := sk.App_Transaction_original_purchase_date(tx)
	if dated { paid_app_customer = bought < paid_app_cutoff }
}
```

In a test build, check the environment expected by that build. Use
`refresh_app_transaction` for an explicit customer retry when the shared
transaction is unavailable. StoreKit may ask the customer to sign in.
To send the compact signed record to your server, read
`App_Verification_jws(item)`. The returned Odin string survives destruction
of the verification and belongs to the caller.
[[Apple's app transaction;https://developer.apple.com/documentation/storekit/apptransaction]]

**Choosing a workflow on iOS and macOS**

- **At launch** start the transaction updates listener, recover unfinished
  deliveries, and rebuild access from verified entitlements or subscription
  status. On a failed scan keep the last complete snapshot. On shutdown stop
  listeners and watches, then wait for their close callbacks before reusing
  the application storage.
- **When the buyer taps** use the product examples above for an unlock, credit
  pack, fixed-duration pass or automatically renewing plan. Use
  `purchase_confirm_in` with the originating controller on iOS 18.2+ or
  window in a macOS 15.2+ deployment build. A local StoreKit configuration exercises these flows
  without charging the customer.
- **When a purchase changes later** use transaction updates for delivery and
  revocation, a subscription watch for billing state and renewal preferences,
  and a storefront watch to reload available products and localized prices.
  A grace deadline, cancellation of the next renewal, a refund request and a
  signed revocation each have different consequences for access.
- **When reconciling accounts** persist the signed account token, transaction
  ID and the delivery decision. Use the account-bound credit example for
  consumables and the history example for forwarding signed records. Offer a
  customer-initiated restore for missing purchases.

The vendor package exposes introductory offer terms and group eligibility.
Promotional-offer signing, win-back offer redemption and server-side JWS
verification need separate integrations. The examples above use the local
StoreKit APIs available to an arm64 app on iOS or macOS.
*/
package darwin_StoreKit
