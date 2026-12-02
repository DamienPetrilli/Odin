package swift_import_test

import "core:mem"
import "core:strings"
import "core:time"
import cf "core:sys/darwin/CoreFoundation"
import swift "core:sys/darwin/Swift"
foreign import fixture "swift:fixture/SwiftImportFixture"

string_calls: int
collection_calls: int
actor_calls: int

COLLECTION_TEXT :: "A longer UTF-8 string: 日本語, café, and 🦉\x00tail"

string_counted :: proc(task: swift.Task, count: u64) {
	assert(count == take_expected(task) && pthread_main_np() == 1)
	string_calls += 1
}

string_received :: proc(task: swift.Task) {
	_ = take_expected(task)
	assert(task != nil && pthread_main_np() == 1)
	string_calls += 1
}

check_strings :: proc() {
	state := Value_Allocator{backing = context.allocator, remaining = -1}
	context.allocator = mem.Allocator{procedure = value_allocator, data = &state}
	samples := []string{
		"", "hello", "a\x00b", "é", "e\u0301", "日本語 🦉",
		"A string longer than Swift's inline storage: café, books, and 🦉",
	}
	for sample in samples {
		expected := strings.concatenate({"[", sample, "]"})
		result := fixture.decorate(sample) or_else panic("String conversion")
		assert(result == expected && len(result) == len(sample)+2)
		delete(result)
		delete(expected)
		count := fixture.utf8_count(sample) or_else panic("String argument")
		assert(count == u64(len(sample)))
		value := fixture.TextValue_init(sample) or_else panic("String field")
		result = fixture.TextValue_text(value) or_else panic("String getter")
		fixture.TextValue_destroy(value)
		assert(result == sample)
		delete(result)
		outcome := fixture.text_outcome(sample) or_else panic("String enum")
		item := outcome.(fixture.TextOutcome_Text)
		assert(item.value == sample)
		fixture.TextOutcome_destroy(outcome)

		// The caller may overwrite and free its UTF-8 immediately after start.
		// The Swift task must own independent text through suspension.
		input := strings.clone(sample)
		task, ok := fixture.utf8_count_later(input, string_counted)
		assert(ok)
		track_task(task, u64(len(sample)))
		if len(input) != 0 { mem.set(raw_data(input), 0xff, len(input)) }
		delete(input)
	}
	assert(fixture.receive_text("hello"))
	task, started := fixture.receive_text_later("hello", string_received)
	assert(started)
	track_task(task)
	for invalid in ([]string{"\xff", "\xc0\x80", "\xed\xa0\x80", "\xf0\x9f"}) {
		text, ok := fixture.decorate(invalid)
		assert(!ok && len(text) == 0)
		assert(!fixture.receive_text(invalid))
		bad_task, bad_started := fixture.utf8_count_later(invalid, string_counted)
		assert(!bad_started && bad_task == nil)
	}
	state.remaining = 0
	text, ok := fixture.decorate("allocation failure")
	assert(!ok && len(text) == 0)
	state.remaining = -1
	begin := time.tick_now()
	for string_calls != len(samples)+1 {
		cf.RunLoopRunInMode(cf.kRunLoopDefaultMode, 0.01, false)
		assert(time.tick_since(begin) < 10*time.Second)
	}
	assert(state.allocations == state.frees)
	check_collections()
}

texts_received :: proc(task: swift.Task, values: []fixture.TextValue, error: fixture.Call_Error) {
	expected := take_expected(task)
	defer fixture.Call_Error_destroy(error)
	if expected == 0 {
		assert(values == nil && error != nil)
	} else {
		assert(error == nil && len(values) == 1)
		value := fixture.TextValue_copy(values[0]) or_else panic("Array element")
		fixture.Array_TextValue_destroy(values)
		text := fixture.TextValue_text(value) or_else panic("Array element text")
		fixture.TextValue_destroy(value)
		assert(text == COLLECTION_TEXT)
		delete(text)
	}
	collection_calls += 1
}

echo_received :: proc(task: swift.Task, values: []string, ok: bool) {
	_ = take_expected(task)
	assert(task != nil && ok && len(values) == 1)
	assert(values[0] == COLLECTION_TEXT)
	for text in values { delete(text) }
	delete(values)
	collection_calls += 1
}

accepted_text :: proc(task: swift.Task, outcome: fixture.ValueOutcome, error: fixture.Call_Error) {
	assert(pthread_main_np() == 1)
	expected := take_expected(task)
	defer fixture.Call_Error_destroy(error)
	if expected == 0 {
		assert(error != nil)
	} else {
		assert(error == nil)
		item := outcome.(fixture.ValueOutcome_Accepted)
		assert(fixture.Value_value(item.value) == expected)
		fixture.ValueOutcome_destroy(outcome)
	}
	actor_calls += 1
}

isolated_finished :: proc(task: swift.Task, result: u64) {
	_ = take_expected(task)
	assert(task != nil && result == 1 && pthread_main_np() == 1)
	actor_calls += 1
}

check_collections :: proc() {
	state := Value_Allocator{backing = context.allocator, remaining = -1}
	context.allocator = mem.Allocator{procedure = value_allocator, data = &state}
	inputs := []string{"", "hello", COLLECTION_TEXT}
	values := fixture.echo_texts(inputs) or_else panic("Array input")
	assert(len(values) == len(inputs))
	for text, i in values {
		assert(text == inputs[i])
		delete(text)
	}
	delete(values)
	for remaining in 0..<3 {
		state.remaining = remaining
		failed, ok := fixture.echo_texts(inputs)
		assert(!ok && failed == nil && state.allocations == state.frees)
	}
	state.remaining = -1
	invalid, valid := fixture.echo_texts([]string{COLLECTION_TEXT, "\xff"})
	assert(!valid && invalid == nil && state.allocations == state.frees)
	input := strings.clone(COLLECTION_TEXT)
	names := []string{input}
	task, ok := fixture.TextValue_lookup(names, texts_received)
	assert(ok)
	track_task(task, 1)
	task, ok = fixture.echo_texts_later(names, echo_received)
	assert(ok)
	track_task(task)
	mem.set(raw_data(input), 0xff, len(input))
	delete(input)
	names[0] = "overwritten"
	task, ok = fixture.TextValue_lookup(nil, texts_received)
	assert(ok)
	track_task(task)
	for text in ([]string{"", COLLECTION_TEXT}) {
		value := fixture.TextValue_init(text) or_else panic("Text initialization")
		task, ok = fixture.TextValue_accept(value, accepted_text)
		assert(ok)
		track_task(task, u64(len(text)))
		fixture.TextValue_destroy(value)
	}
	task, ok = fixture.isolated(isolated_finished)
	assert(ok)
	track_task(task)
	expected_calls := 3
	select_options := fixture.TextValue_select_options_if_available()
	assert((select_options != nil) == fixture.has_versioned_increment())
	if select_options != nil {
		value := fixture.TextValue_init("a") or_else panic("Text initialization")
		option := fixture.TextOption_init(42) or_else panic("Option initialization")
		options := []fixture.TextOption{option, option}
		for count in ([]int{0, 2}) {
			task = select_options(value, options[:count], accepted_text) or_else panic("Select options")
			track_task(task, 1 if count == 0 else 2)
			expected_calls += 1
		}
		fixture.TextOption_destroy(option)
		fixture.TextValue_destroy(value)
	}
	begin := time.tick_now()
	for collection_calls != 3 || actor_calls != expected_calls {
		cf.RunLoopRunInMode(cf.kRunLoopDefaultMode, 0.01, false)
		assert(time.tick_since(begin) < 10*time.Second)
	}
	assert(fixture.live_value_count() == 0 && state.allocations == state.frees)
}
