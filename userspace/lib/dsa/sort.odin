#+vet !unused-procedures
package dsa

// `before` is a strict order: whether a sorts before b, and false both ways for equal items.

// Heapsort: https://xlinux.nist.gov/dads/HTML/heapSort.html. In place, and O(n log n) for
// any input. Not stable: equal items end up in any order, unless `before` compares something else as well.
sort :: proc "contextless" (items: []$T, before: proc "contextless" (a, b: ^T) -> bool) {
	for i := len(items) / 2 - 1; i >= 0; i -= 1 {
		heap_sink(items, i, before)
	}
	for end := len(items) - 1; end > 0; end -= 1 {
		items[0], items[end] = items[end], items[0]
		heap_sink(items[:end], 0, before)
	}
}

// Restores the heap below `from`: moves the item there down until no child sorts after it.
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

// Insertion sort: https://xlinux.nist.gov/dads/HTML/insertionSort.html. Stable, and fast for a list
// that is almost sorted. O(n^2) otherwise, so for about a hundred items at most.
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
