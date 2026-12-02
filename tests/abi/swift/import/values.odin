package swift_import_test

import "core:mem"
import "core:time"
import cf "core:sys/darwin/CoreFoundation"
import swift "core:sys/darwin/Swift"
foreign import fixture "swift:fixture/SwiftImportFixture"

Value_Allocator :: struct {
	backing: mem.Allocator,
	allocations, frees: int,
	remaining: int,
	unique_input: fixture.Value,
}

Allocation_Header :: struct {
	original: rawptr,
	size: int,
	guard: u64,
}

// Canaries surround each allocation independently of the imported value's
// runtime size. The recorded allocator must also be used when context changes.
value_allocator :: proc(
	data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
	old_memory: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	state := cast(^Value_Allocator)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if state.unique_input != nil { assert(fixture.Value_unique_lifetime(state.unique_input)) }
		if state.remaining == 0 { return nil, .Out_Of_Memory }
		if state.remaining > 0 { state.remaining -= 1 }
		align := max(alignment, align_of(Allocation_Header))
		prefix := mem.align_forward_int(size_of(Allocation_Header), align)
		original, err := mem.alloc(prefix + size + size_of(u64), align, state.backing)
		if err != .None { return nil, err }
		value := rawptr(uintptr(original) + uintptr(prefix))
		header := cast(^Allocation_Header)(uintptr(value) - size_of(Allocation_Header))
		header^ = {original, size, GUARD}
		guard := GUARD
		mem.copy(rawptr(uintptr(value) + uintptr(size)), &guard, size_of(guard))
		state.allocations += 1
		return (cast([^]byte)value)[:size], .None
	case .Free:
		if old_memory == nil { return nil, .None }
		header := cast(^Allocation_Header)(uintptr(old_memory) - size_of(Allocation_Header))
		guard: u64
		mem.copy(&guard, rawptr(uintptr(old_memory) + uintptr(header.size)), size_of(guard))
		assert(header.guard == GUARD && guard == GUARD)
		state.frees += 1
		mem.free(header.original, state.backing)
		return nil, .None
	case:
		return nil, .Mode_Not_Implemented
	}
}

value_calls: int
error_calls: int
iterator_calls: int

test_iterator: fixture.ValueSequence_Iterator
mutating_value: fixture.Value

iterator_received :: proc(task: swift.Task, result: Maybe(fixture.Validation_Value), ok: bool) {
	_ = take_expected(task)
	assert(ok)
	iterator := test_iterator
	defer fixture.Optional_Validation_Value_destroy(result)
	iterator_calls += 1
	if iterator_calls == 1 {
		validation, present := result.?
		assert(present)
		item := validation.(fixture.Validation_Value_Valid)
		assert(fixture.Value_value(item.value) == 73)
		next, started := fixture.ValueSequence_Iterator_next(iterator, iterator_received)
		assert(started)
		track_task(next)
	} else {
		assert(iterator_calls == 2 && result == nil)
		fixture.ValueSequence_Iterator_destroy(iterator)
	}
}

check_enums :: proc() {
	named := fixture.named_payload() or_else panic("Named generic payload")
	item := named.(fixture.NamedPayload_Value_Named)
	payload := fixture.GenericTypeParam_copy(item.value) or_else panic("Independent payload")
	fixture.NamedPayload_Value_destroy(named)
	assert(fixture.GenericTypeParam_first(payload) == 11 && fixture.GenericTypeParam_last(payload) == 55)
	fixture.GenericTypeParam_destroy(payload)
	void_value := fixture.named_void() or_else panic("Nominal Void result")
	assert(fixture.Void_value(void_value) == 73)
	fixture.Void_destroy(void_value)
	fixture.actual_void()

	for selection in 0..<3 {
		result := fixture.value_outcome(u64(selection)) or_else panic("Enum result")
		switch item in result {
		case fixture.ValueOutcome_Accepted:
			assert(selection == 1)
			value := fixture.Value_copy(item.value) or_else panic("Independent payload")
			fixture.ValueOutcome_destroy(result)
			assert(fixture.Value_value(value) == 73)
			fixture.Value_destroy(value)
		case fixture.ValueOutcome_Pending:
			assert(selection == 0)
			fixture.ValueOutcome_destroy(result)
		case fixture.ValueOutcome_Cancelled:
			assert(selection == 2)
			fixture.ValueOutcome_destroy(result)
		case fixture.ValueOutcome_Unknown:
			panic("Unexpected new case")
		}
	}
	result := fixture.value_outcome(99) or_else panic("Evolved enum result")
	when #config(EVOLVED_VALUE_ENUM, false) {
		_, unknown := result.(fixture.ValueOutcome_Unknown)
		assert(unknown && fixture.read_outcome(result) == 33)
		kept := fixture.ValueOutcome_copy(result) or_else panic("Unknown copy")
		fixture.ValueOutcome_destroy(result)
		result = fixture.echo_outcome(kept) or_else panic("Unknown round trip")
		fixture.ValueOutcome_destroy(kept)
		assert(fixture.read_outcome(result) == 33)
	} else {
		_, pending := result.(fixture.ValueOutcome_Pending)
		assert(pending)
	}
	fixture.ValueOutcome_destroy(result)
	assert(fixture.live_value_count() == 0)
}

check_error :: proc(task: swift.Task, error: fixture.Call_Error) {
	expected := take_expected(task)
	assert((error == nil) == (expected != 0))
	if error != nil {
		copy := fixture.Call_Error_copy(error) or_else panic("Error copy")
		fixture.Call_Error_destroy(error)
		fixture.Call_Error_destroy(copy)
	}
	error_calls += 1
}

checked_value :: proc(task: swift.Task, value: fixture.Value, error: fixture.Call_Error) {
	if error == nil {
		assert(fixture.Value_value(value) == expected_values[task])
		fixture.Value_destroy(value)
	} else {
		assert(value == nil)
	}
	check_error(task, error)
}

checked_scalar :: proc(task: swift.Task, value: u64, error: fixture.Call_Error) {
	assert(value == expected_values[task])
	check_error(task, error)
}

value_finished :: proc(task: swift.Task, value: fixture.Value) {
	_ = take_expected(task)
	assert(task != nil && pthread_main_np() == 1)
	assert(context.user_ptr == &value_calls)
	assert(fixture.Value_value(value) == 26)
	// All copied input values have been destroyed before this callback. Only
	// the owned result and the mutating receiver remain alive.
	fixture.Value_destroy(value)
	value_calls += 1
}

read_finished :: proc(task: swift.Task, result: u64) {
	assert(take_expected(task) == 73 && result == 17)
	value_calls += 1
}

mutation_finished :: proc(task: swift.Task) {
	_ = take_expected(task)
	assert(fixture.Value_value(mutating_value) == 26)
	fixture.Value_destroy(mutating_value)
	value_calls += 1
}

check_optional_owner :: proc() {
	zero := fixture.Value_init(0) or_else panic("Missing zero receiver")
	defer fixture.Value_destroy(zero)
	one := fixture.Value_init(1) or_else panic("Missing receiver")
	defer fixture.Value_destroy(one)
	{
		context.allocator = mem.nil_allocator()
		empty := fixture.Value_wide(zero) or_else panic("Empty wide optional allocated")
		assert(empty == nil)
		item, ok := fixture.Value_wide(one)
		assert(!ok && item == nil && fixture.live_value_count() == 2)
		large, read := fixture.Value_large(one)
		assert(!read && large == nil && fixture.live_value_count() == 2)
	}
	wide := fixture.Value_wide(one) or_else panic("Cannot read wide optional")
	assert(fixture.WideValue_last(wide.(fixture.WideValue)) == 1)
	fixture.Optional_WideValue_destroy(wide)
	large := fixture.Value_large(one) or_else panic("Cannot read large optional")
	assert(large != nil)
	fixture.Optional_LargeBlock_destroy(large)
	assert(fixture.live_value_count() == 2)
	buffer: [256]byte
	arena := mem.Arena{data = buffer[:]}
	owned: fixture.Value
	{
		context.allocator = mem.arena_allocator(&arena)
		absent := fixture.Value_successor(zero) or_else panic("Missing empty optional")
		assert(absent == nil && arena.offset == 0)
		context.allocator = swift.value_arena_allocator(&arena)
		item := fixture.Value_successor(one) or_else panic("Optional value allocation failed")
		owned = item.(fixture.Value)
		assert(fixture.Value_value(owned) == 2)
	}
	kept := fixture.Value_copy(owned) or_else panic("Copy failed")
	mixed := make([]fixture.Value, 2)
	mixed[0] = owned
	mixed[1] = fixture.Value_copy(one) or_else panic("Copy failed")
	fixture.Array_Value_destroy(mixed)
	for &b in buffer { b = 0xcc }
	assert(fixture.Value_value(kept) == 2)
	fixture.Value_destroy(kept)
	assert(fixture.live_value_count() == 2)
	{
		arena = {data = buffer[:1]}
		context.allocator = swift.value_arena_allocator(&arena)
		absent := fixture.Value_successor(zero) or_else panic("Empty optional needs no allocation")
		assert(absent == nil)
		item, ok := fixture.Value_successor(one)
		assert(!ok && item == nil && fixture.live_value_count() == 2)
	}
}

check_enum_owner :: proc() {
	buffer: [512]byte
	arena := mem.Arena{data = buffer[:]}
	item: fixture.WideOutcome
	{
		context.allocator = swift.value_arena_allocator(&arena)
		empty := fixture.wide_outcome(0) or_else panic("Empty wide enum")
		_, absent := empty.(fixture.WideOutcome_Empty)
		assert(absent && arena.offset > size_of(swift.Value_Temporary))
		fixture.WideOutcome_destroy(empty)

		// Leave room for exactly the enum's measured storage. Its projected
		// payload must stay alive in that allocation until we destroy it.
		arena = {data = buffer[:arena.offset]}
		item = fixture.wide_outcome(73) or_else panic("Wide payload needed another allocation")
		assert(fixture.live_value_count() == 1)
	}
	copy := fixture.WideOutcome_copy(item) or_else panic("Independent wide enum copy")
	fixture.WideOutcome_destroy(item)
	for &b in buffer { b = 0xcc }
	{
		context.allocator = mem.panic_allocator()
		last := fixture.WideOutcome_last(copy) or_else panic("Borrowed enum getter")
		assert(last == 73)
	}
	payload := copy.(fixture.WideOutcome_Item)
	assert(fixture.WideValue_last(payload.value) == 73)
	fixture.WideOutcome_destroy(copy)
	{
		large := fixture.large_outcome(91) or_else panic("Large enum")
		defer fixture.LargeOutcome_destroy(large)
		{
			context.allocator = mem.nil_allocator()
			_, ok := fixture.LargeOutcome_last(large)
			assert(!ok && fixture.live_value_count() == 1)
		}
		last := fixture.LargeOutcome_last(large) or_else panic("Large enum retry")
		assert(last == 91 && fixture.live_value_count() == 1)
	}
	assert(fixture.live_value_count() == 0)

	// A small enum may use an inline temporary. Its payload still needs
	// independent storage that survives the imported procedure's return.
	{
		arena = {data = buffer[:]}
		context.allocator = swift.value_arena_allocator(&arena)
		small := fixture.value_outcome(1) or_else panic("Small enum")
		value := small.(fixture.ValueOutcome_Accepted).value
		address := uintptr(value)
		assert(address >= uintptr(&buffer[0]) && address < uintptr(&buffer[0])+uintptr(arena.offset))
		assert(fixture.Value_value(value) == 73)
		fixture.ValueOutcome_destroy(small)
		assert(fixture.live_value_count() == 0)
	}
}

check_values :: proc() {
	check_enum_owner()
	check_optional_owner()
	assert(fixture.live_value_count() == 0)
	state := Value_Allocator{backing = context.allocator, remaining = -1}
	allocator := mem.Allocator{procedure = value_allocator, data = &state}
	context.allocator = allocator
	a := fixture.Value_init(17) or_else panic("Value initialization failed")
	b := fixture.Value_copy(a) or_else panic("Value copy failed")
	assert(fixture.live_value_count() == 1)
	fixture.Value_increment(a, 9)
	assert(fixture.read_value(a) == 26 && fixture.read_value(b) == 17)
	fixture.Value_destroy(a)
	// Destruction must use the allocator saved at allocation time, even when
	// the current context refuses allocations and frees.
	{
		context.allocator = mem.panic_allocator()
		fixture.Value_destroy(b)
	}
	assert(fixture.live_value_count() == 0 && state.allocations == state.frees)
	check_enums()
	// Constructors consume nontrivial arguments. The binding must copy both
	// the resilient value and the string, then relinquish only those copies.
	a = fixture.Value_init(73) or_else panic("Constructor input")
	for remaining in 0..<2 {
		state.remaining = remaining
		failed_pair, initialized := fixture.ValuePair_init(a, "A constructor-owned string longer than inline storage")
		assert(!initialized && failed_pair == nil)
		assert(fixture.Value_value(a) == 73 && state.allocations-state.frees == 1)
	}
	state.remaining = -1
	pair := fixture.ValuePair_init(a, "A constructor-owned string longer than inline storage") or_else panic("Consuming initializer")
	fixture.Value_destroy(a)
	b = fixture.ValuePair_value(pair) or_else panic("Owned field")
	title := fixture.ValuePair_title(pair) or_else panic("String field")
	fixture.ValuePair_destroy(pair)
	assert(fixture.Value_value(b) == 73 && title == "A constructor-owned string longer than inline storage")
	fixture.Value_destroy(b)
	delete(title)
	assert(fixture.live_value_count() == 0 && state.allocations == state.frees)

	nested := fixture.Value_Nested_init(73) or_else panic("Nested initialization failed")
	assert(fixture.Value_Nested_value(nested) == 73)
	fixture.Value_Nested_destroy(nested)

	a = fixture.Value_initial() or_else panic("Static getter failed")
	b = fixture.make_value(9) or_else panic("Value factory failed")
	// Fail each allocation in an async start: first input, second input,
	// then the uninitialized result. No completion or leaked copy is allowed.
	for remaining in 0..<3 {
		state.remaining = remaining
		task, ok := fixture.add_values_later(a, b, value_finished)
		assert(!ok && task == nil && value_calls == 0)
		assert(fixture.live_value_count() == 2)
		assert(state.allocations - state.frees == 2)
	}
	state.remaining = -1
	context.user_ptr = &value_calls
	task, ok := fixture.add_values_later(a, b, value_finished)
	assert(ok)
	track_task(task)
	task, ok = fixture.Value_adding_later(a, 9, value_finished)
	assert(ok)
	track_task(task)
	task, ok = fixture.Value_read_later(a, read_finished)
	assert(ok)
	track_task(task, 73)
	for amount in ([2]u64{0, 9}) {
		expected := u64(0)
		if amount != 0 { expected = 26 }
		task, ok = fixture.Value_checked_adding_later(a, amount, checked_value)
		assert(ok)
		track_task(task, expected)
		task, ok = fixture.checked_later(amount, checked_scalar)
		assert(ok)
		track_task(task, amount)
		task, ok = fixture.checked_void_later(amount, check_error)
		assert(ok)
		track_task(task, amount)
	}
	fixture.Value_destroy(a)
	fixture.Value_destroy(b)
	// A mutating receiver is borrowed, so changes must reach the original.
	a = fixture.make_value(17) or_else panic("Value factory failed")
	mutating_value = a
	task, ok = fixture.Value_increment_later(a, 9, mutation_finished)
	assert(ok)
	track_task(task)
	sequence := fixture.ValueSequence_current() or_else panic("Sequence getter")
	iterator := fixture.ValueSequence_make_iterator(sequence) or_else panic("Iterator")
	fixture.ValueSequence_destroy(sequence)
	test_iterator = iterator
	task, ok = fixture.ValueSequence_Iterator_next(iterator, iterator_received)
	assert(ok)
	track_task(task)
	begin := time.tick_now()
	for value_calls != 4 || error_calls != 6 || iterator_calls != 2 {
		cf.RunLoopRunInMode(cf.kRunLoopDefaultMode, 0.01, false)
		assert(time.tick_since(begin) < 10*time.Second)
	}
	assert(fixture.live_value_count() == 0)
	assert(state.allocations == state.frees)
}
