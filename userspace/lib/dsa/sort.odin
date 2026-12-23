#+vet !unused-procedures
package dsa

// `before` says whether a has to come before b. For two that are alike it is false both ways.

// Heapsort: https://xlinux.nist.gov/dads/HTML/heapSort.html. It needs no memory, and is never slow for a bad
// order. Those that are alike can end up in any order, unless `before` decides by something else as well.
sort :: proc "contextless" (items: []$T, before: proc "contextless" (a, b: ^T) -> bool) {
	for i := len(items) / 2 - 1; i >= 0; i -= 1 {
		heap_sink(items, i, before)
	}
	for end := len(items) - 1; end > 0; end -= 1 {
		items[0], items[end] = items[end], items[0]
		heap_sink(items[:end], 0, before)
	}
}

// Moves an item down until none below it has to come behind it.
@(private)
heap_sink :: proc "contextless" (heap: []$T, from: int, before: proc "contextless" (a, b: ^T) -> bool) {
	at := from
	for {
		child := at * 2 + 1
		if child >= len(heap) {
			return
		}
		if child + 1 < len(heap) && before(&heap[child], &heap[child + 1]) {
			child += 1
		}
		if !before(&heap[at], &heap[child]) {
			return
		}
		heap[at], heap[child] = heap[child], heap[at]
		at = child
	}
}

// Insertion sort: https://xlinux.nist.gov/dads/HTML/insertionSort.html. Those that are alike keep their order,
// and what is almost sorted takes no time. For a hundred or so: twice as many take four times as long.
sort_few :: proc "contextless" (items: []$T, before: proc "contextless" (a, b: ^T) -> bool) {
	for i in 1 ..< len(items) {
		item := items[i]
		at := i
		for ; at > 0 && before(&item, &items[at - 1]); at -= 1 {
			items[at] = items[at - 1]
		}
		items[at] = item
	}
}
